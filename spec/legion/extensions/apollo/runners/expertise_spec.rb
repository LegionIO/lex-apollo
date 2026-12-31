# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/runners/expertise'

RSpec.describe Legion::Extensions::Apollo::Runners::Expertise, :apollo_database do
  let(:runner) { described_class }
  let(:database) { Legion::Data::Model::Apollo::Entry.db }
  let(:entry_model) { Legion::Data::Model::Apollo::Entry }
  let(:expertise_model) { Legion::Data::Model::Apollo::Expertise }

  describe '#get_expertise' do
    it 'returns persisted expertise ordered by proficiency' do
      expertise_model.create(agent_id: 'worker-1', domain: 'vault', proficiency: 0.8, entry_count: 2)
      expertise_model.create(agent_id: 'worker-2', domain: 'vault', proficiency: 0.6, entry_count: 1)

      expertise_model.each do |row|
        entry_model.create(status: 'confirmed', is_inference: false, source_agent: row.agent_id, knowledge_domain: row.domain)
      end

      result = runner.get_expertise(domain: 'vault', min_proficiency: 0.0)

      expect(result).to include(success: true, domain: 'vault', count: 2)
      expect(result[:entries].map { |entry| entry[:agent_id] }).to eq(%w[worker-1 worker-2])
      expect(result[:entries].map { |entry| entry[:proficiency] }).to eq([0.8, 0.6])
      expect(result).not_to have_key(:complete)
      expect(runner.get_expertise(domain: nil)).to include(success: true, domain: nil, entries: [], count: 0)
    end

    it 'bounds distinct source-backed owner/domain pairs without changing stored Unicode spelling' do
      pairs = [%w[worker-b Café], %w[worker-a Café], %w[worker-a Café], %w[worker-b Café]]
      pairs.each do |agent, domain|
        expertise_model.create(agent_id: agent, domain: domain, proficiency: 0.0)
        entry_model.create(status: 'confirmed', source_agent: agent, knowledge_domain: domain)
      end
      [{ is_latest: false }, { status: 'archived' }, { expires_at: Time.now - 60 }, { forget_reason: 'withdrawn' },
       { access_scope: 'local' }, { is_inference: true }, { status: 'candidate' }].each_with_index do |attributes, index|
        agent = "ineligible-#{index}"
        expertise_model.create(agent_id: agent, domain: 'other', proficiency: 0.9)
        entry_model.create({ status: 'confirmed', source_agent: agent, knowledge_domain: 'other' }.merge(attributes))
      end
      expertise_model.create(agent_id: 'cached-only', domain: 'other', proficiency: 0.9)

      expected = pairs.uniq.sort_by { |agent, domain| [domain, agent] }.map { |agent, domain| { agent_id: agent, domain: domain } }
      result = runner.get_expertise(domain: nil, all_domains: true, limit: 3, min_proficiency: 0.0)
      expect(result).to include(success: true, entries: expected, count: 3, complete: true)
      expect(runner.get_expertise(domain: nil, all_domains: true, limit: 2, min_proficiency: 0.0))
        .to include(entries: expected.first(2), count: 2, complete: false)
      expect(runner.get_expertise(domain: nil, all_domains: true, limit: 4, min_proficiency: 0.1))
        .to include(entries: [], count: 0, complete: true)
    end

    it 'requires an explicit positive integer bound for the all-domain inventory' do
      [nil, 0, -1, 1.5, '2'].each do |limit|
        expect { runner.get_expertise(domain: nil, all_domains: true, limit: limit) }
          .to raise_error(ArgumentError, 'limit must be a positive integer')
      end
      expect { runner.get_expertise(domain: 'vault', all_domains: true, limit: 2) }
        .to raise_error(ArgumentError, 'all_domains requires domain: nil')
    end
  end

  describe '#domains_at_risk' do
    it 'counts distinct agents per domain using SQL aggregation' do
      expertise_model.create(agent_id: 'worker-1', domain: 'vault', proficiency: 0.8, entry_count: 2)
      expertise_model.create(agent_id: 'worker-2', domain: 'vault', proficiency: 0.7, entry_count: 1)
      expertise_model.create(agent_id: 'worker-1', domain: 'claims', proficiency: 0.7, entry_count: 1)

      expertise_model.each do |row|
        entry_model.create(status: 'confirmed', is_inference: false, source_agent: row.agent_id, knowledge_domain: row.domain)
      end

      result = runner.domains_at_risk(min_agents: 3)

      expect(result).to include(success: true, min_agents: 3, count: 2)
      expect(result[:domains]).to contain_exactly(
        include(domain: 'claims', agent_count: 1), include(domain: 'vault', agent_count: 2)
      )
    end
  end

  describe '#agent_profile' do
    it 'returns one agent profile ordered by domain' do
      expertise_model.create(agent_id: 'worker-1', domain: 'vault', proficiency: 0.8, entry_count: 2)
      expertise_model.create(agent_id: 'worker-1', domain: 'claims', proficiency: 0.7, entry_count: 1)
      expertise_model.create(agent_id: 'worker-2', domain: 'vault', proficiency: 0.6, entry_count: 1)

      expertise_model.each do |row|
        entry_model.create(status: 'confirmed', is_inference: false, source_agent: row.agent_id, knowledge_domain: row.domain)
      end

      result = runner.agent_profile(agent_id: 'worker-1')

      expect(result).to include(success: true, agent_id: 'worker-1', count: 2)
      expect(result[:entries].map { |entry| entry[:domain] }).to eq(%w[claims vault])
    end
  end

  it 'requires current evidence for each exact domain without inferring normalized topic absence' do
    expertise_model.create(agent_id: 'departing', domain: 'Café', proficiency: 0.8)
    expertise_model.create(agent_id: 'departing', domain: 'Café', proficiency: 0.7)
    expertise_model.create(agent_id: 'other', domain: "Cafe\u0301", proficiency: 0.9)
    entry_model.create(status: 'confirmed', source_agent: 'departing', knowledge_domain: 'Café')
    alternative = entry_model.create(status: 'confirmed', source_agent: 'other', knowledge_domain: "Cafe\u0301", is_latest: false)
    coverage = Legion::Extensions::Apollo::Helpers::ExpertiseCoverage
    expect(coverage.sole_domains(expertise: expertise_model, agent_id: 'departing').select_map(:domain)).to eq(['Café'])
    expect(runner.get_expertise(domain: "Cafe\u0301")[:entries]).to be_empty
    alternative.update(is_latest: true)
    expect(runner.get_expertise(domain: "Cafe\u0301")[:entries]).to contain_exactly(include(agent_id: 'other'))
    expect(coverage.sole_domains(expertise: expertise_model, agent_id: 'departing').select_map(:domain)).to eq(['Café'])
    expertise_model.create(agent_id: 'same-domain', domain: 'Café', proficiency: 0.9)
    staged = entry_model.create(status: 'confirmed', source_agent: 'same-domain', knowledge_domain: 'Café', is_latest: false)
    expect(coverage.sole_domains(expertise: expertise_model, agent_id: 'departing').select_map(:domain)).to eq(['Café'])
    staged.update(is_latest: true)
    expect(coverage.sole_domains(expertise: expertise_model, agent_id: 'departing').select_map(:domain)).to be_empty
  end

  describe '#aggregate' do
    def aggregate_page(size:, **)
      current = Legion::Extensions::Apollo.settings
      allow(runner).to receive(:settings).and_return(current.merge(expertise: current.fetch(:expertise).merge(aggregate_batch_size: size)))
    end

    def observe_sql(**, &)
      logger = Object.new
      logger.define_singleton_method(:info, &)
      database.loggers << logger
    end

    it 'refreshes unchanged scores and writes changed values once per batch across both agents and domains' do
      aggregate_page(size: 3)
      rows = Array.new(8) do |i|
        agent = "worker-#{i % 2}"
        domain = "skill-#{i / 2}"
        entry_model.create(status: 'confirmed', is_inference: false, source_agent: agent, knowledge_domain: domain, confidence: 0.5)
        expertise_model.create(agent_id: agent, domain: domain, proficiency: 0.5, entry_count: 1, last_active_at: Time.utc(2001))
      end
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'worker-1', knowledge_domain: 'skill-0', confidence: 0.25)
      statements = []
      observe_sql { |sql| statements << sql if sql.include?('apollo_expertise') }

      expect(runner.aggregate).to include(success: true, agents: 2, domains: 4)
      expect(statements.count { |sql| sql.match?(/\A(?:\([^)]*\)\s*)?SELECT\b/i) }).to eq(3)
      updates = statements.grep(/UPDATE/i)
      expect(updates.size).to eq(3)
      expect(updates.grep(/proficiency/i).size).to eq(1)
      expect(rows.map { |row| row.refresh.entry_count }).to eq([1, 2, 1, 1, 1, 1, 1, 1])
      expect(rows.fetch(1).proficiency).to be_within(0.000001).of(0.375 * Math.log2(3))
      expect(rows.map(&:last_active_at)).to all(be > Time.utc(2001))
    end

    it 'inserts missing groups in bounded batches and preserves unrelated rows, duplicate keys and timestamps newer than the scan' do
      aggregate_page(size: 4)
      9.times { |i| entry_model.create(status: 'confirmed', is_inference: false, source_agent: "worker-#{i}", knowledge_domain: 'ruby', confidence: 0.72) }
      untouched = expertise_model.create(agent_id: 'absent', domain: 'ruby', entry_count: 41)
      first = expertise_model.create(agent_id: 'worker-0', domain: 'ruby', entry_count: 42)
      duplicate = expertise_model.create(agent_id: 'worker-0', domain: 'ruby', entry_count: 43)
      active = expertise_model.create(agent_id: 'worker-1', domain: 'ruby', entry_count: 44, last_active_at: Time.now + 300)
      writes = []
      observe_sql { |sql| writes << sql if sql.match?(/INSERT INTO .*apollo_expertise/i) }

      expect(runner.aggregate).to include(success: true, agents: 9, domains: 1)
      expect(writes.size).to be <= 3
      expect(runner.aggregate).to include(success: true, agents: 9, domains: 1)
      expect(expertise_model.count).to eq(11)
      expect([untouched, first, duplicate, active].map { |row| row.refresh.entry_count }).to eq([41, 1, 43, 44])
    end

    it 'stops at a batch boundary on shutdown, skips new scans and recomputes the rest on restart' do
      aggregate_page(size: 2)
      7.times { |i| entry_model.create(status: 'confirmed', is_inference: false, source_agent: "worker-#{i}", knowledge_domain: 'ruby', confidence: 0.72) }
      scans = []
      original = Legion::Settings[:client][:shutting_down]
      interrupt = true
      observe_sql do |sql|
        scans << sql if sql.match?(/SELECT .*apollo_entries.*GROUP BY/im)
        Legion::Settings[:client][:shutting_down] = true if interrupt && sql.match?(/INSERT INTO .*apollo_expertise/i)
      end

      expect(runner.aggregate).to include(success: false, deferred: true, reason: :shutting_down)
      expect(expertise_model.count).to eq(2)
      expect(runner.aggregate).to include(success: false, deferred: true, reason: :shutting_down)
      expect(scans.size).to eq(1)
      interrupt = false
      Legion::Settings[:client][:shutting_down] = false
      expect(runner.aggregate).to include(success: true, agents: 7, domains: 1)
      expect(expertise_model.count).to eq(7)
    ensure
      Legion::Settings[:client][:shutting_down] = original
    end

    it 'rejects an invalid batch size before touching any groups' do
      aggregate_page(size: 0)
      expect { runner.aggregate }.to raise_error(ArgumentError, /aggregate_batch_size/)
    end

    it 'leaves a newly ingested pair intact when the write lands between batch selection and insertion' do
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'worker-1', knowledge_domain: 'ruby', confidence: 0.8)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'worker-2', knowledge_domain: 'ruby', confidence: 0.9)
      writer = expertise_model
      inserted = false
      observe_sql do |sql|
        next if inserted || !sql.match?(/SELECT .*apollo_expertise/i)

        inserted = true
        writer.create(agent_id: 'worker-1', domain: 'ruby', entry_count: 2, proficiency: 0.92, last_active_at: Time.now)
      end

      expect(runner.aggregate).to include(success: true, agents: 2, domains: 1)
      expect(inserted).to be(true)
      expect(expertise_model.order(:agent_id).select_map(:entry_count)).to eq([2, 1])
    end

    it 'returns an explicit error when canonical Apollo models are unavailable' do
      hide_const('Legion::Data::Model::Apollo')

      expect(runner.aggregate).to include(success: false, error: 'apollo_data_not_available')
    end

    it 'groups by agent and domain without collapsing domain collisions' do
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'ruby', confidence: 0.8)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'ruby', confidence: 0.6)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'python', confidence: 0.9)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-2', knowledge_domain: 'ruby', confidence: 0.7)

      result = runner.aggregate

      expect(result).to include(success: true, agents: 2, domains: 2)
      rows = expertise_model.order(:agent_id, :domain).all.map { |row| [row.agent_id, row.domain, row.entry_count] }
      expect(rows).to eq([['agent-1', 'python', 1], ['agent-1', 'ruby', 2], ['agent-2', 'ruby', 1]])
      expect(expertise_model.where(agent_id: 'agent-1', domain: 'ruby').count).to eq(1)
    end

    it 'derives a missing domain from the first serialized tag' do
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: nil, tags: '["vault"]', confidence: 0.8)

      expect(runner.aggregate).to include(success: true, agents: 1, domains: 1)
      expect(expertise_model.first.values).to include(agent_id: 'agent-1', domain: 'vault', entry_count: 1)
    end

    it 'aggregates confidence and counts while preserving missing-domain and nil-confidence behavior' do
      sql = []
      logger = Object.new
      logger.define_singleton_method(:info) { |statement| sql << statement }
      database.loggers << logger

      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'ruby', confidence: 0.8)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'ruby', confidence: 0.6)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: 'ruby', confidence: nil)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: 'agent-1', knowledge_domain: nil, tags: '[]', confidence: 0.5)
      entry_model.create(status: 'confirmed', is_inference: false, source_agent: nil, knowledge_domain: 'ruby', confidence: 1.0)

      expect(runner.aggregate).to include(success: true, agents: 1, domains: 2)
      ruby = expertise_model.first(agent_id: 'agent-1', domain: 'ruby')
      expect(ruby.entry_count).to eq(3)
      expect(ruby.proficiency).to be_within(0.000001).of(((0.8 + 0.6) / 3) * Math.log2(4))
      expect(expertise_model.first(agent_id: 'agent-1', domain: 'general').entry_count).to eq(1)
      expect(sql).to include(a_string_matching(/SELECT .*avg.*FROM .*apollo_entries.*GROUP BY/im))
    end

    it 'returns zero counts for an empty canonical entry table' do
      expect(runner.aggregate).to include(success: true, agents: 0, domains: 0)
    end
  end
end
