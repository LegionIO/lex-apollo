# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/gaia_integration'
require 'legion/extensions/apollo/runners/entity_watchdog'
RSpec.describe Legion::Extensions::Apollo::GaiaIntegration do
  describe '.publishable?' do
    it 'never publishes protected state even when confidence and novelty are high' do
      insight = { confidence: 0.95, novelty: 0.8, content: 'fixture' }
      [{ access_scope: 'private' }, { 'access_scope' => 'private' }, { tags: %w[bond attachment] }, { gaia_private: true }].each do |attributes|
        expect(described_class.publishable?(insight: insight.merge(attributes))).to be false
      end
    end

    it 'uses configured thresholds without overriding a zero gate' do
      Legion::Settings.with_overlay(extensions: { apollo: { confidence: { write_gate: 0.0, novelty_gate: 0.8 } } }) do
        expect(described_class.publishable?(insight: { confidence: 0.1, novelty: 0.9 })).to be(true)
        expect(described_class.publishable?(insight: { confidence: 0.9, novelty: 0.5 })).to be(false)
      end
    end

    it 'returns true when above thresholds' do
      expect(described_class.publishable?(insight: { confidence: 0.8, novelty: 0.5 })).to be true
    end

    it 'returns false when below confidence' do
      expect(described_class.publishable?(insight: { confidence: 0.3, novelty: 0.5 })).to be false
    end

    it 'returns false when below novelty' do
      expect(described_class.publishable?(insight: { confidence: 0.8, novelty: 0.1 })).to be false
    end

    it 'returns false with empty hash' do
      expect(described_class.publishable?(insight: {})).to be false
    end
  end

  describe '.handle_mesh_departure' do
    it 'uses the configured critical threshold only for domains with no remaining expert', :apollo_database do
      %w[storage compute networking].each { |domain| Legion::Data::Model::Apollo::Expertise.create(domain: domain, agent_id: 'retiring') }
      Legion::Data::Model::Apollo::Expertise.create(domain: 'storage', agent_id: 'remaining')
      Legion::Data::Model::Apollo::Expertise.each do |row|
        Legion::Data::Model::Apollo::Entry.create(status: 'confirmed', source_agent: row.agent_id, knowledge_domain: row.domain)
      end
      expect(described_class.handle_mesh_departure(agent_id: 'retiring')).to include(severity: :warning)
      allow(Legion::Extensions::Apollo).to receive(:settings).and_return(expertise: { critical_domain_threshold: 1 })
      expect(described_class.handle_mesh_departure(agent_id: 'retiring'))
        .to include(severity: :critical, domains_at_risk: contain_exactly('compute', 'networking'))
    end

    it 'preserves the unavailable outcome when Entry is not registered', :apollo_database do
      hide_const('Legion::Data::Model::Apollo::Entry')
      expect(described_class.handle_mesh_departure(agent_id: 'test')).to be_nil
    end

    it 'returns nil when canonical expertise model is unavailable' do
      expect(described_class.handle_mesh_departure(agent_id: 'test')).to be_nil
    end
  end

  describe '.publish_insight' do
    it 'returns nil when not publishable' do
      expect(described_class.publish_insight(insight: { confidence: 0.1, novelty: 0.1 }, agent_id: 'test')).to be_nil
    end

    it 'calls client when publishable and client available' do
      client_double = instance_double(Legion::Extensions::Apollo::Client)
      allow(Legion::Extensions::Apollo::Client).to receive(:new).and_return(client_double)
      allow(client_double).to receive(:store_knowledge).and_return({ success: true })

      result = described_class.publish_insight(
        insight:  { confidence: 0.9, novelty: 0.5, content: 'test insight', domain: 'fact' },
        agent_id: 'test-agent'
      )
      expect(result).to eq({ success: true })
    end

    it 'passes :observation as content_type regardless of domain' do
      client_double = instance_double(Legion::Extensions::Apollo::Client)
      allow(Legion::Extensions::Apollo::Client).to receive(:new).and_return(client_double)
      allow(client_double).to receive(:store_knowledge).and_return({ success: true })

      described_class.publish_insight(
        insight:  { confidence: 0.9, novelty: 0.5, content: 'insight', domain: 'clinical' },
        agent_id: 'test-agent'
      )
      expect(client_double).to have_received(:store_knowledge).with(
        hash_including(content_type: :observation)
      )
    end
  end

  describe 'entity watchdog workflow' do
    it 'reports missing canonical TaskLog instead of claiming a scan completed' do
      watchdog = Legion::Extensions::Apollo::Runners::EntityWatchdog
      allow(watchdog).to receive(:settings).and_return(
        Legion::Extensions::Apollo.default_settings.merge(
          entity_watchdog: Legion::Extensions::Apollo.default_settings[:entity_watchdog].merge(enabled: true)
        )
      )
      hide_const('Legion::Data::Model::TaskLog') if defined?(Legion::Data::Model::TaskLog)

      expect(watchdog.scan_and_ingest).to include(
        success: false, error: 'task_log_not_available', ingested: 0
      )
    end
  end
end
