# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/helpers/tag_normalizer'
require 'legion/extensions/apollo/helpers/writeback'

RSpec.describe Legion::Extensions::Apollo::Helpers::Writeback do
  let(:settings) { Legion::Extensions::Apollo.default_settings }

  before do
    settings[:writeback][:enabled] = true
    settings[:data][:apollo_write] = true
    allow(described_class).to receive(:settings).and_return(settings)
    allow(Legion::Extensions::Apollo::Runners::Writeback).to receive(:settings).and_return(settings)
  end

  let(:base_request) do
    double('Request',
           metadata: {},
           messages: [{ role: 'user', content: 'How does RabbitMQ clustering work?' }],
           caller:   { requested_by: { identity: 'user@example.com', type: :human } })
  end

  let(:base_response) do
    double('Response',
           message:    { content: 'RabbitMQ clustering works by...' * 20 },
           model:      'claude-sonnet-4-6',
           tool_calls: [])
  end

  describe 'research capture eligibility' do
    it 'returns false for short responses' do
      short = double('Response', message: { content: 'yes' }, tool_calls: [])
      expect(described_class.send(:writeback_should_capture?, response: short, enrichments: {})).to be false
    end

    it 'returns false when no research tools were used' do
      expect(described_class.send(:writeback_should_capture?, response: base_response, enrichments: {})).to be false
    end

    it 'returns true when research tools were used' do
      enrichments = {}
      long_response = double('Response',
                             message:    { content: 'x' * 100 },
                             model:      'claude-sonnet-4-6',
                             tool_calls: [{ name: 'read_file' }])
      expect(described_class.send(:writeback_should_capture?, response: long_response, enrichments: enrichments)).to be true
    end

    it 'returns false for echo chamber (apollo had results, no additional research)' do
      enrichments = {
        'rag_context:apollo_results' => { count: 3 },
        'tool_calls'                 => []
      }
      long_response = double('Response', message: { content: 'x' * 100 }, tool_calls: [])
      expect(described_class.send(:writeback_should_capture?, response: long_response, enrichments: enrichments)).to be false
    end

    it 'recognizes canonical research tools represented by typed objects or either hash key style' do
      response_type = Data.define(:message, :tools)
      tool_type = Data.define(:name)
      tools = [{ name: 'read_file' }, { 'name' => 'search_files' },
               tool_type.new(name: 'search_content'), tool_type.new(name: 'run_command')]
      decisions = tools.map do |tool|
        response = response_type.new(message: { content: 'Independent research findings. ' * 4 }, tools: [tool])
        described_class.send(:writeback_should_capture?, response: response, enrichments: {})
      end

      expect(decisions).to all(be true)
    end

    it 'does not mistake a non-research canonical tool for new evidence' do
      response = Data.define(:message, :tools).new(
        message: { content: 'An answer based only on existing Apollo knowledge. ' * 4 },
        tools:   [Data.define(:name).new(name: 'apollo_query')]
      )

      expect(described_class.send(:writeback_should_capture?, response:    response,
                                                              enrichments: { 'rag_context:apollo_results' => { count: 3 } })).to be false
    end

    it 'retains research evidence supplied through enrichments when the final response has no tools' do
      response = Data.define(:message, :tools).new(message: { content: 'Completed research findings. ' * 4 }, tools: [])

      expect(described_class.send(:writeback_should_capture?, response:    response,
                                                              enrichments: { 'tool_calls' => [{ 'name' => 'read_file' }] })).to be true
    end
  end

  describe 'writeback payload preparation' do
    it 'applies partial writeback budgets to content and normalized tags' do
      settings[:writeback].merge!(max_content_length: 60, min_tag_length: 5, max_tags: 1)
      payload = described_class.send(:writeback_build_payload, request: base_request, response: base_response)
      expect(payload[:tags]).to eq(['rabbitmq'])
      expect(payload[:content].length).to eq(60)
      settings[:writeback][:max_tags] = 6
      expect { described_class.send(:writeback_build_payload, request: base_request, response: base_response) }
        .to raise_error(ArgumentError, /max_tags/)
    end

    it 'builds payload with identity context' do
      payload = described_class.send(:writeback_build_payload,
                                     request:        base_request,
                                     response:       base_response,
                                     source_channel: 'chat')
      expect(payload[:submitted_by]).to eq('user@example.com')
      expect(payload[:source_agent]).to eq('claude-sonnet-4-6')
      expect(payload[:content_type]).to eq('observation')
      expect(payload[:source_channel]).to eq('chat_synthesis')
    end

    it 'truncates content to max length' do
      long_response = double('Response',
                             message: { content: 'x' * 10_000 },
                             model:   'test')
      payload = described_class.send(:writeback_build_payload, request: base_request, response: long_response)
      expect(payload[:content].length).to be <= 4000
    end

    it 'includes content_hash' do
      payload = described_class.send(:writeback_build_payload, request: base_request, response: base_response)
      expect(payload[:content_hash]).to be_a(String)
      expect(payload[:content_hash].length).to eq(32)
    end

    it 'normalizes tags' do
      payload = described_class.send(:writeback_build_payload, request: base_request, response: base_response)
      expect(payload[:tags]).to all(match(/\A[a-z0-9-]+\z/))
    end
  end

  describe '.evaluate_and_route', :apollo_database do
    let(:response) { double('Response', message: { content: 'research findings ' * 10 }, model: 'producer-model', tool_calls: [{ name: 'read_file' }]) }
    let(:provenance) do
      { space_id: 'a' * 64, provider: 'embed-provider', model: 'embed-model', instance: 'local', model_revision: nil,
        identity_source: 'instance', dimensions: 2, task: 'document', prefixes: { document: '', query: '' }, normalization: 'none' }
    end

    before do
      stub_const('Legion::LLM::Call::Embeddings', Module.new)
      allow(Legion::LLM::Call::Embeddings).to receive(:generate).and_return(
        vector: [0.6, 0.8], provider: 'embed-provider', model: 'embed-model', instance: 'local', dimensions: 2, embedding_provenance: provenance
      )
      allow(Legion::LLM).to receive(:started?).and_return(true)
      allow(Legion::LLM).to receive(:can_embed?).and_return(true)
      allow(Legion::Data).to receive(:can_write?).with(:apollo_entries).and_return(true)
    end

    it 'skips personalized research before payload construction or embedding' do
      expect(described_class).not_to receive(:writeback_build_payload)
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      allow(base_request).to receive(:metadata).and_return(gaia_private: true)
      expect(described_class.evaluate_and_route(request: base_request, response: response))
        .to include(skipped: true, reason: :private_gaia_state)
      allow(base_request).to receive(:metadata).and_return({})
      %w[gaia:advisory gaia:partner_model gaia:system_prompt].each do |key|
        expect(described_class.evaluate_and_route(request: base_request, response: response, enrichments: { key => {} }))
          .to include(skipped: true, reason: :private_gaia_state)
      end
    end

    it 'applies the same policy to nested metadata, enrichments and private matches' do
      expect(described_class).not_to receive(:writeback_build_payload)
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      [{ 'incognito' => true }, { 'gaia:advisory' => {} }, { matches: [{ gaia_private: true }] },
       { source_channel: 'gaia', access_scope: 'private' }, { tags: %w[partner interaction] }].each do |protected_input|
        allow(base_request).to receive(:metadata).and_return(context: protected_input)
        expect(described_class.evaluate_and_route(request: base_request, response: response))
          .to include(skipped: true, reason: :private_gaia_state)
        allow(base_request).to receive(:metadata).and_return({})
        expect(described_class.evaluate_and_route(request: base_request, response: response, enrichments: { context: protected_input }))
          .to include(skipped: true, reason: :private_gaia_state)
      end
    end

    it 'uses the canonical user message, model and provider from a real inference response' do
      request = Legion::LLM::Inference::Request.build(messages: [{ role: :user, content: 'Ruby transport replication' }])
      response = Legion::LLM::Inference::Response.build(
        request_id: request.id, conversation_id: 'fixture',
        message: { role: :assistant, content: 'Research findings ' * 8, model: 'producer', provider: 'fixture' },
        tools: [{ name: 'read_file' }]
      )
      expect(described_class).to receive(:writeback_route_payload).with(
        payload: hash_including(tags: %w[ruby transport replication], source_agent: 'producer', source_model: 'producer', source_provider: 'fixture')
      ).and_return(success: true)

      expect(described_class.evaluate_and_route(request: request, response: response)).to eq(success: true)
    end

    it 'rejects private state inside canonical user messages before deriving tags or generating vectors' do
      request = Legion::LLM::Inference::Request.build(
        messages: [{ role: :user, content: 'private query', metadata: { matches: [{ gaia_private: true }] } }]
      )
      expect(described_class).not_to receive(:writeback_build_payload)
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      expect(described_class.evaluate_and_route(request: request, response: response)).to include(skipped: true, reason: :private_gaia_state)
    end

    it 'passes real generated vectors and original context to ingestion' do
      received = []
      knowledge = Module.new do
        define_singleton_method(:handle_ingest) do |**input|
          received << input
          { success: true }
        end
      end
      stub_const('Legion::Extensions::Apollo::Runners::Knowledge', knowledge)
      allow(base_request).to receive(:metadata).and_return(context: { request_id: 'research' }, identity_principal_id: 21, access_scope: 'private')

      expect(described_class.evaluate_and_route(request: base_request, response: response)[:success]).to be true
      expect(received.first).to include(embedding: [0.6, 0.8], embedding_provenance: provenance, source_model: 'producer-model',
                                        context: { request_id: 'research' }, identity_principal_id: 21, access_scope: 'private')
    end

    it 'propagates rejected ingestion instead of silently switching to an unchecked broker path' do
      knowledge = Module.new do
        def self.handle_ingest(**)
          { success: false, error: :rejected }
        end
      end
      stub_const('Legion::Extensions::Apollo::Runners::Knowledge', knowledge)
      expect { described_class.evaluate_and_route(request: base_request, response: response) }.to raise_error(IOError)
    end

    it 'propagates embedding errors rather than capturing fabricated vectors' do
      allow(Legion::LLM::Call::Embeddings).to receive(:generate).and_return(vector: nil)
      expect { described_class.evaluate_and_route(request: base_request, response: response) }
        .to raise_error(Legion::Extensions::Apollo::Helpers::Embedding::Error)
    end

    it 'requires accepted publication when this node cannot generate embeddings' do
      allow(Legion::LLM).to receive(:can_embed?).and_return(false)
      message = instance_double(Legion::Extensions::Apollo::Transport::Messages::Writeback, publish!: { accepted: false })
      allow(Legion::Extensions::Apollo::Transport::Messages::Writeback).to receive(:new).and_return(message)
      expect { described_class.evaluate_and_route(request: base_request, response: response) }.to raise_error(IOError)
    end
  end

  describe '.content_hash' do
    it 'normalizes whitespace before hashing' do
      hash1 = described_class.content_hash(content: 'hello  world')
      hash2 = described_class.content_hash(content: 'hello world')
      expect(hash1).to eq(hash2)
    end
  end
end
