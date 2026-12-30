# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'legion/extensions/apollo/runners/gas'

RSpec.describe Legion::Extensions::Apollo::Runners::Gas, :apollo_database do
  let(:audit_event) do
    {
      request_id:            'req-1',
      messages:              [{ role: :user, content: 'What is pgvector?' }],
      response_content:      'pgvector uses HNSW indexes.',
      routing:               { provider: :test },
      access_scope:          'private',
      identity_principal_id: 42,
      content_sanitized:     true
    }
  end

  before do
    allow(described_class).to receive(:settings).and_return(
      Legion::Extensions::Apollo.default_settings.merge(gas: Legion::Extensions::Apollo.default_settings[:gas].merge(enabled: true))
    )
    allow(Legion::Extensions::Apollo::Runners::EntityExtractor).to receive(:extract_entities)
      .and_return(success: true, entities: [{ name: 'pgvector', type: 'repository' }])
  end

  it 'skips events without an exchange response' do
    result = described_class.process(request_id: 'req-1', messages: [])

    expect(result).to include(success: true, phases_completed: 0, reason: 'no content')
  end

  it 'does not process audit events by default' do
    allow(described_class).to receive(:settings).and_return(Legion::Extensions::Apollo.default_settings)
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:handle_ingest)

    expect(described_class.process(**audit_event)).to include(success: true, phases_completed: 0, reason: 'disabled')
  end

  it 'stays disabled in a standalone process before host discovery' do
    script = <<~'RUBY'
      require 'legion/extensions/apollo/runners/gas'
      Legion::LLM.define_singleton_method(:started?) { raise 'unexpected provider access' }
      result = Legion::Extensions::Apollo::Runners::Gas.process(**Legion::JSON.load($stdin.read))
      puts "APOLLO_RESULT=#{Legion::JSON.dump(result)}"
    RUBY
    Dir.mktmpdir('apollo-gas-settings') do |directory|
      environment = { 'LEGION_SETTINGS_DIRS' => directory, 'LEGION_DNS_BOOTSTRAP' => 'false' }
      stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, '-Ilib', '-e', script, stdin_data: Legion::JSON.dump(audit_event))
      expect(status).to be_success, stderr
      expect(ApolloSpecOutput.parse(stdout)).to include(success: true, phases_completed: 0, reason: 'disabled')
    end
  end

  it 'rejects audit events without explicit private ownership and sanitized content' do
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:handle_ingest)

    [audit_event.except(:identity_principal_id), audit_event.merge(access_scope: 'global'),
     audit_event.except(:content_sanitized), audit_event.merge(response_content: 'Contact alice@example.com')].each do |event|
      expect(described_class.process(**event)).to include(success: true, phases_completed: 0, reason: 'unsafe_audit_event')
    end
  end

  it 'excludes marked partner exchanges before invoking a model, even when audit ingestion is enabled' do
    expect(described_class).not_to receive(:gas_phase_comprehend)
    expect(Legion::LLM).not_to receive(:started?)
    [audit_event.merge(gaia_private: true), audit_event.merge(metadata: { gaia_private: true })].each do |event|
      expect(described_class.process(**event)).to include(success: true, phases_completed: 0, reason: 'unsafe_audit_event')
    end
  end

  it 'does not deposit the raw response when the LLM is unavailable' do
    allow(Legion::LLM).to receive(:started?).and_return(false)
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:handle_ingest)

    expect(described_class.process(**audit_event)).to include(success: true, phases_completed: 0, reason: 'llm_unavailable')
  end

  it 'uses the native structured helper for each stage without synthetic GAIA caller identity' do
    calls = []
    allow(Legion::LLM).to receive(:structured) do |messages:, schema:, **options|
      calls << options.merge(messages: messages, schema: schema)
      { data: { schema[:properties].keys.first => [] } }
    end
    described_class.send(:gas_llm_comprehend, [{ content: 'question' }], 'answer')
    described_class.send(:gas_llm_classify_relation, { content: 'first' }, { id: 1, content: 'second' })
    described_class.send(:gas_llm_synthesize, [])
    expect(calls.map { |call| call[:phase] }).to eq(%w[gas_comprehend gas_relate gas_synthesize])
    expect(calls).to all(include(caller: { extension: 'lex-apollo' },
                                 messages: [include(role: :user, content: a_kind_of(String))], schema: include(type: :object)))
  end

  it 'avoids invoking inference when the audit store is disconnected' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    expect(described_class).not_to receive(:gas_phase_comprehend)
    Legion::Settings.with_overlay(data: { connected: false }) do
      expect(described_class.process(**audit_event)).to include(success: false, phases_completed: 0, error: 'apollo_data_not_available')
    end
  end

  it 'stores clean derived facts privately and scopes semantic lookup to the caller' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend)
      .and_return([{ content: 'HNSW is an approximate search index', content_type: :fact }])
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:retrieve_relevant)
      .and_return(success: true, entries: [], count: 0)
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:handle_ingest)
      .and_return(success: true, entry_id: 7)
    expect(Legion::LLM).not_to receive(:structured)

    result = described_class.process(**audit_event)

    expect(result).to include(success: true, phases_completed: 5, facts: 1)
    expect(result).not_to have_key(:anticipations)
    expect(result[:deposited]).to include(deposited: 1, failed: 0, facts: 1)
    expect(Legion::Extensions::Apollo::Runners::Knowledge).to have_received(:retrieve_relevant)
      .with(hash_including(requesting_principal_id: 42))
    expect(Legion::Extensions::Apollo::Runners::Knowledge).to have_received(:handle_ingest)
      .with(hash_including(access_scope: 'private', identity_principal_id: 42,
                           content: 'HNSW is an approximate search index'))
  end

  it 'skips sensitive generated facts before lookup or deposit' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend)
      .and_return([{ content: 'alice@example.com', content_type: :fact }])
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:retrieve_relevant)
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:handle_ingest)

    expect(described_class.process(**audit_event)).to include(success: true, facts: 0)
  end

  it 'reports partial deposit failure without claiming success' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend)
      .and_return([{ content: 'HNSW is an approximate search index', content_type: :fact }])
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:retrieve_relevant)
      .and_return(success: true, entries: [], count: 0)
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:handle_ingest)
      .and_return(success: false, error: 'write rejected')

    result = described_class.process(**audit_event)

    expect(result).to include(success: false, phases_completed: 5)
    expect(result[:deposited]).to include(deposited: 0, failed: 1)
  end

  it 'propagates programming errors during audit processing' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend).and_raise(NoMethodError, 'missing implementation')
    expect { described_class.process(**audit_event) }.to raise_error(NoMethodError, 'missing implementation')
  end

  it 'sends the original parser error to the native handler and returns a generic failure' do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend) { Legion::JSON.load('synthetic private document') }
    expect(described_class).to receive(:handle_exception) do |error, **context|
      expect(error).to be_a(Legion::JSON::ParseError)
      expect(error.data).to eq('synthetic private document')
      expect(error.cause).to be_a(StandardError)
      expect(error.backtrace).not_to be_empty
      expect(context).to eq(level: :error, operation: :apollo_gas_process)
    end
    expect(described_class.process(**audit_event)).to eq(success: false, phases_completed: 0, error: 'audit_processing_failed')
  end

  it 'reports the original driver error once and preserves deposit failure counts' do
    original = Sequel::DatabaseError.new('synthetic private entry')
    original.wrapped_exception = IOError.new('synthetic database message')
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:handle_ingest).and_raise(original)
    expect(described_class).to receive(:handle_exception).once.with(equal(original), level: :warn, operation: :apollo_gas_deposit_entry)
    result = described_class.send(:gas_phase_deposit, facts: [{ content: 'synthetic fact', content_type: :fact }],
                                  relations: [], synthesis: [], audit_event: audit_event)
    expect(result).to include(deposited: 0, failed: 1, facts: 0)
    expect(result.to_s).not_to include('synthetic private entry', 'synthetic database message')
  end

  it 'returns a structured failure when a dependency raises' do
    failure = IOError.new('retrieval unavailable')
    expect(described_class).to receive(:handle_exception).once.with(equal(failure), level: :error, operation: :apollo_gas_process)
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:retrieve_relevant).and_raise(failure)
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(described_class).to receive(:gas_llm_comprehend)
      .and_return([{ content: 'HNSW is an approximate search index', content_type: :fact }])

    result = described_class.process(**audit_event)

    expect(result).to include(success: false, phases_completed: 0, error: 'audit_processing_failed')
    expect(result.to_s).not_to include('retrieval unavailable')
  end
end
