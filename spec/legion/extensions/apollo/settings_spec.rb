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

  it 'merges standalone defaults once and retains explicit values across reload' do
    script = <<~'RUBY'
      require 'legion/settings'
      require 'tmpdir'
      Dir.mktmpdir do |directory|
        path = File.join(directory, 'settings.json')
        overrides = { confidence: { write_gate: 0.0 }, query: { default_limit: 4 }, writeback: { enabled: false } }
        File.write(path, Legion::JSON.dump({ extensions: { apollo: overrides, other: { enabled: true } } }))
        Legion::Settings.load(config_file: path, force: true)
        require 'legion/extensions/apollo/gaia_integration'
        client = Legion::Extensions::Apollo::Client.new
        first = client.query_knowledge(query: 'fixture')
        enabled = Legion::Extensions::Apollo.settings[:writeback][:enabled]
        overrides[:query][:default_limit] = 6
        File.write(path, Legion::JSON.dump({ extensions: { apollo: overrides, other: { enabled: true } } }))
        Legion::Settings.load(config_file: path, force: true)
        second = client.query_knowledge(query: 'fixture')
        data = { first: first, second: second, enabled: enabled, sibling: Legion::Settings[:extensions][:other],
                 confidence: client.settings[:confidence] }
        puts "APOLLO_RESULT=#{Legion::JSON.dump(data)}"
      end
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script, chdir: File.expand_path('../../../..', __dir__))
    expect(status).to be_success, stderr
    expect(ApolloSpecOutput.parse(stdout)).to include(
      first: include(limit: 4, min_confidence: 0.3), second: include(limit: 6, min_confidence: 0.3),
      enabled: false, sibling: { enabled: true }, confidence: include(write_gate: 0.0, novelty_gate: 0.3)
    )
  end

  it 'honors partial settings and zero gates without writing defaults back or caching an old snapshot' do
    overrides = { confidence: { write_gate: 0.0 }, query: { default_limit: 4 } }
    integration = Legion::Extensions::Apollo::GaiaIntegration
    client = Legion::Extensions::Apollo::Client.new

    Legion::Settings.with_overlay(extensions: { apollo: overrides }) do
      expect(integration.publishable?(insight: { confidence: 0.15, novelty: 0.4 })).to be(true)
      expect(integration.publishable?(insight: { confidence: 0.15, novelty: 0.3 })).to be(false)
      expect(integration.publishable?(insight: { confidence: 0.9, novelty: 1.0, gaia_private: true })).to be(false)
      expect(client.query_knowledge(query: 'fixture')).to include(limit: 4, min_confidence: 0.3)
      expect(overrides).to eq(confidence: { write_gate: 0.0 }, query: { default_limit: 4 })
      overrides[:query][:default_limit] = 6
      expect(client.query_knowledge(query: 'fixture')).to include(limit: 6)
    end

    expect(client.query_knowledge(query: 'fixture')).to include(limit: 10, min_confidence: 0.3)
  end

  it 'keeps concurrent overlays local and looks up limits through the native helper' do
    ready = Queue.new
    start = Queue.new
    threads = [2, 6].map do |limit|
      Thread.new do
        Legion::Settings.with_overlay(extensions: { apollo: { query: { default_limit: limit } } }) do
          ready << true
          start.pop
          Legion::Extensions::Apollo::Client.new.query_knowledge(query: 'fixture')[:limit]
        end
      end
    end
    threads.size.times { ready.pop }
    threads.size.times { start << true }
    expect(threads.map(&:value)).to eq([2, 6])
    expect(described_class.settings[:query][:default_limit]).to eq(10)
  end

  it 'rejects invalid confidence gates before publishing while keeping private entries ineligible' do
    integration = Legion::Extensions::Apollo::GaiaIntegration
    expect(Legion::Extensions::Apollo::Client).not_to receive(:new)
    [nil, false, '0', -1, 2.0, Float::NAN].each do |value|
      Legion::Settings.with_overlay(extensions: { apollo: { confidence: { write_gate: value } } }) do
        expect(integration.publishable?(insight: { gaia_private: true })).to be(false)
        expect { integration.publish_insight(insight: { confidence: 0.8, novelty: 0.5 }, agent_id: 'local') }
          .to raise_error(ArgumentError, /write_gate/)
      end
    end
  end
end
