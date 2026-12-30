# frozen_string_literal: true

require 'spec_helper'
require 'fixtures/apollo_postgres'

RSpec.describe 'Apollo published model writes', :apollo_database do
  it 'builds PostgreSQL scalar updates and bounded CTE writes through the published models' do
    database = Sequel.mock(host: :postgres, server_version: 170_000)
    database.extension(:pg_array, :pg_json)
    models = [Legion::Data::Model::Apollo::Entry, Legion::Data::Model::Apollo::Expertise]
    previous = models.to_h { |model| [model, model.dataset] }
    connection = Legion::Data::Connection.sequel
    begin
      models.each { |model| model.set_dataset(database[model.table_name]) }
      Legion::Data::Connection.sequel = database
      database.sqls
      entry = { id: '11111111-1111-1111-1111-111111111111', content: 'source', access_scope: 'global' }
      Legion::Extensions::Apollo::Runners::Knowledge.send(:knowledge_boost_entry_after_query, entry: entry)
      boost = database.sqls.last
      expect(boost).to match(/"confidence" = \(SELECT least\(\("confidence" \+ 0\.02\), 1\.0\) WHERE \("confidence" IS NOT NULL\)\)/)
      expect(boost).to include('"access_count" = ("access_count" + 1)', '"is_latest"', '"forget_reason"')
      database.fetch = [{ id: entry[:id], agent_id: 'worker', domain: 'ruby', entry_count: 1, proficiency: 0.5 }]
      expertise = Legion::Extensions::Apollo::Runners::Expertise
      expertise.send(:expertise_write_batch, groups: [{ agent_id: 'worker', domain: 'ruby', entry_count: 2, average_confidence: 0.8 }],
                                            cap: 1.0, started: Time.utc(2026))
      statements = database.sqls
      expect(statements.grep(/UPDATE/i).size).to eq(1)
      update = statements.grep(/UPDATE/i).first
      expect(update).to include('WITH "changes"', '"last_active_at" <=', '"last_active_at" IS NULL')
      expect(update).to match(/coalesce\(\(SELECT "entry_count" FROM "changes".*LIMIT 1\), "entry_count"\)/m)
      expect(update).to match(/CAST\("changes"\."id" AS .+?\) = CAST\("apollo_expertise"\."id" AS .+?\)/)
      expertise.send(:expertise_insert_missing, rows: [['new', 'ruby', 1, 0.5]], started: Time.utc(2026))
      insert = database.sqls.last
      expect(insert).to include('WITH "candidates"', 'EXISTS (SELECT', '"agent_id" = "candidates"."agent_id"',
                                '"domain" = "candidates"."domain"')
      expect(insert).not_to include('"changes"')
    ensure
      previous.each { |model, dataset| model.set_dataset(dataset) }
      Legion::Data::Connection.sequel = connection
    end
  end

  it 'preserves concurrent, nullable, bounded and late-ingest writes on isolated PostgreSQL UUID tables' do
    skip 'PostgreSQL server tools are unavailable' unless %w[initdb pg_ctl].all? { |name| ApolloSpecPostgres.binary(name: name) }

    ApolloSpecPostgres.with_database do |database|
      database.create_table(:apollo_entries) do
        column :id, :uuid, primary_key: true, default: Sequel.function(:gen_random_uuid)
        %i[content content_hash content_type source_agent source_provider source_channel knowledge_domain forget_reason].each { |name| String name }
        column :tags, 'text[]'
        column :source_context, :jsonb
        String :access_scope, default: 'global'
        String :status, default: 'confirmed'
        Integer :identity_principal_id
        Integer :identity_id
        TrueClass :is_latest, default: true
        TrueClass :is_inference, default: false
        DateTime :expires_at
        DateTime :updated_at
        Float :confidence, default: 0.5
        Integer :access_count, default: 0
      end
      database.create_table(:apollo_expertise) do
        column :id, :uuid, primary_key: true, default: Sequel.function(:gen_random_uuid)
        String :agent_id
        String :domain
        Integer :entry_count
        Float :proficiency
        DateTime :last_active_at
      end
      entry_model = Legion::Data::Model::Apollo::Entry
      expertise_model = Legion::Data::Model::Apollo::Expertise
      previous = [entry_model, expertise_model].to_h { |model| [model, model.dataset] }
      connection = Legion::Data::Connection.sequel
      begin
        previous.each_key { |model| model.set_dataset(database[model.table_name]) }
        Legion::Data::Connection.sequel = database
        knowledge = Legion::Extensions::Apollo::Runners::Knowledge
        entry = entry_model.create(content: 'source', source_agent: 'worker', knowledge_domain: 'ruby')
        gate = Queue.new
        workers = Array.new(2) do
          Thread.new do
            gate.pop
            knowledge.send(:knowledge_boost_entry_after_query, entry: entry.values)
          end
        end
        2.times { gate << true }
        expect(workers.map(&:value)).to eq([1, 1])
        expect(entry.refresh.confidence).to be_within(0.000001).of(0.54)
        expect(entry.access_count).to eq(2)
        [nil, 0.99].each do |score|
          row = entry_model.create(content: "cap #{score}", source_agent: 'worker', knowledge_domain: 'ruby', confidence: score)
          knowledge.send(:knowledge_boost_entry_after_query, entry: row.values, count_access: false)
          expect(row.refresh.confidence).to eq(score.nil? ? nil : 1.0)
        end
        %w[new late fresh].each { |agent| entry_model.create(source_agent: agent, knowledge_domain: 'ruby') }
        old = expertise_model.create(agent_id: 'worker', domain: 'ruby', entry_count: 99, proficiency: 0.1, last_active_at: Time.utc(2001))
        fresh = expertise_model.create(agent_id: 'fresh', domain: 'ruby', entry_count: 77, proficiency: 0.9, last_active_at: Time.now + 300)
        statements = []
        inserted = false
        logger = Object.new
        logger.define_singleton_method(:info) do |sql|
          statements << sql
          next if inserted || !sql.match?(/SELECT .*FROM .*apollo_expertise/i)

          inserted = true
          expertise_model.create(agent_id: 'late', domain: 'ruby', entry_count: 42, last_active_at: Time.now)
        end
        database.loggers << logger
        expect(Legion::Extensions::Apollo::Runners::Expertise.aggregate).to include(success: true, agents: 4, domains: 1)
        expect(old.refresh.entry_count).to eq(3)
        expect(fresh.refresh.entry_count).to eq(77)
        expect(expertise_model.where(agent_id: 'late').select_map(:entry_count)).to eq([42])
        expect(expertise_model.where(agent_id: 'new').count).to eq(1)
        expect(statements.grep(/UPDATE/i).size).to eq(1)
      ensure
        workers&.each(&:join)
        previous&.each { |model, dataset| model.set_dataset(dataset) }
        Legion::Data::Connection.sequel = connection
      end
    end
  end
end
