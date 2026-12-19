# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'

RSpec.describe Legion::Extensions::Apollo do
  it 'loads publication and client defaults in a process without the host or extension autobuild' do
    script = <<~'RUBY'
      require 'legion/extensions/apollo/gaia_integration'
      integration = Legion::Extensions::Apollo::GaiaIntegration
      client = Legion::Extensions::Apollo::Client.new
      result = {
        accepted: integration.publishable?(insight: { confidence: 0.65 }),
        rejected: integration.publishable?(insight: { confidence: 0.6, novelty: 1.0 }),
        stored: integration.publish_insight(insight: { confidence: 0.8, novelty: 0.5, content: 'fixture' }, agent_id: 'local'),
        query: client.query_knowledge(query: 'fixture'),
        traversal: client.related_entries(entry_id: 42)
      }
      puts "APOLLO_RESULT=#{Legion::JSON.dump(result)}"
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script, chdir: File.expand_path('../../../..', __dir__))
    expect(status).to be_success, stderr
    expect(ApolloSpecOutput.parse(stdout)).to include(
      accepted: true, rejected: false,
      stored: include(action: 'store', source_agent: 'local'),
      query: include(action: 'query', limit: 10, min_confidence: 0.3),
      traversal: include(action: 'traverse', depth: 2)
    )
  end

  it 'honors partial settings and zero gates without writing defaults back or caching an old snapshot' do
    original = Legion::Settings[:extensions][:apollo]
    overrides = { confidence: { write_gate: 0.0 }, query: { default_limit: 4 } }
    Legion::Settings[:extensions][:apollo] = overrides
    integration = Legion::Extensions::Apollo::GaiaIntegration
    client = Legion::Extensions::Apollo::Client.new

    expect(integration.publishable?(insight: { confidence: 0.15, novelty: 0.4 })).to be(true)
    expect(integration.publishable?(insight: { confidence: 0.15, novelty: 0.3 })).to be(false)
    expect(integration.publishable?(insight: { confidence: 0.9, novelty: 1.0, gaia_private: true })).to be(false)
    expect(client.query_knowledge(query: 'fixture')).to include(limit: 4, min_confidence: 0.3)
    expect(overrides).to eq(confidence: { write_gate: 0.0 }, query: { default_limit: 4 })
    overrides[:query][:default_limit] = 6
    expect(client.query_knowledge(query: 'fixture')).to include(limit: 6)
  ensure
    Legion::Settings[:extensions][:apollo] = original
  end

  it 'rejects invalid confidence gates before publishing while keeping private entries ineligible' do
    integration = Legion::Extensions::Apollo::GaiaIntegration
    expect(Legion::Extensions::Apollo::Client).not_to receive(:new)
    [nil, false, '0', -1, 2.0, Float::NAN].each do |value|
      allow(described_class).to receive(:settings).and_return(confidence: { write_gate: value })
      expect(integration.publishable?(insight: { gaia_private: true })).to be(false)
      expect { integration.publish_insight(insight: { confidence: 0.8, novelty: 0.5 }, agent_id: 'local') }
        .to raise_error(ArgumentError, /write_gate/)
    end
  end
end
