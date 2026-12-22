# frozen_string_literal: true

require 'sinatra/base'
require 'open3'
require 'rbconfig'

require 'spec_helper'
require 'legion/extensions/apollo/api'

RSpec.describe Legion::Extensions::Apollo::Api do
  describe '.stats_payload', :apollo_database do
    let(:entry_model) { class_double('Legion::Data::Model::Apollo::Entry') }
    let(:relation_model) { class_double('Legion::Data::Model::Apollo::Relation', count: 4) }
    let(:status_counts) do
      instance_double(
        'StatusCounts',
        all: [
          { status: 'candidate', count: 2 },
          { status: 'confirmed', count: 3 },
          { status: 'archived', count: 1 }
        ]
      )
    end
    let(:content_type_counts) do
      instance_double(
        'ContentTypeCounts',
        all: [
          { content_type: 'document_chunk', count: 5 },
          { content_type: 'observation', count: 1 }
        ]
      )
    end
    let(:active_entries) { instance_double('ActiveEntries', count: 5) }
    let(:recent_entries) { instance_double('RecentEntries', count: 2) }

    before do
      stub_const('Legion::Data::Model::Apollo::Entry', entry_model)
      stub_const('Legion::Data::Model::Apollo::Relation', relation_model)
      allow(entry_model).to receive(:count).and_return(6)
      allow(entry_model).to receive(:avg).with(:confidence).and_return(0.81234)
      allow(entry_model).to receive(:exclude).with(status: 'archived').and_return(active_entries)
      allow(entry_model).to receive(:where).and_return(recent_entries)
      allow(entry_model).to receive(:group_and_count).with(:status).and_return(status_counts)
      allow(entry_model).to receive(:group_and_count).with(:content_type).and_return(content_type_counts)
    end

    it 'returns the health UI metrics expected by Interlink' do
      payload = described_class.stats_payload(now: Time.utc(2026, 4, 28, 12, 0, 0))

      expect(payload).to include(
        total_entries:   6,
        recent_24h:      2,
        avg_confidence:  0.812,
        total_relations: 4
      )
      expect(payload[:by_status]).to include(
        'candidate' => 2,
        'confirmed' => 3,
        'archived'  => 1,
        'active'    => 5
      )
      expect(payload[:by_content_type]).to eq(
        'document_chunk' => 5,
        'observation'    => 1
      )
    end

    it 'keeps entry statistics available when the optional relation model is absent' do
      hide_const('Legion::Data::Model::Apollo::Relation') if defined?(Legion::Data::Model::Apollo::Relation)

      payload = described_class.stats_payload(now: Time.utc(2026, 4, 28, 12, 0, 0))

      expect(payload).to include(total_entries: 6, recent_24h: 2, avg_confidence: 0.812)
      expect(payload).not_to have_key(:total_relations)
    end

    context 'when legion-data exposes namespaced Apollo models' do
      before do
        hide_const('Legion::Data::Model::Apollo::Entry') if defined?(Legion::Data::Model::Apollo::Entry)
        hide_const('Legion::Data::Model::Apollo::Relation') if defined?(Legion::Data::Model::Apollo::Relation)
        stub_const('Legion::Data::Model::Apollo::Entry', entry_model)
        stub_const('Legion::Data::Model::Apollo::Relation', relation_model)
      end

      it 'uses the namespaced models for stats' do
        payload = described_class.stats_payload(now: Time.utc(2026, 4, 28, 12, 0, 0))

        expect(payload).to include(
          total_entries:   6,
          recent_24h:      2,
          avg_confidence:  0.812,
          total_relations: 4
        )
      end
    end

    it 'returns an apollo data error when the entry model is unavailable' do
      hide_const('Legion::Data::Model::Apollo::Entry')

      expect(described_class.stats_payload).to eq(error: 'apollo_data_not_available')
    end
  end

  describe 'HTTP identity boundaries' do
    let(:http_script) do
      <<~'RUBY'
        require 'sequel'
        require 'sequel/extensions/pg_array'
        require 'rspec'
        require 'sinatra/base'
        require 'rack/mock'
        require 'spec_helper'
        require 'legion/extensions/apollo/api'
        module Legion
          module LLM
            module Call
              module Embeddings
                def self.generate(text:, task: :document, **)
                  ApolloSpecEmbedding.result(task: task)
                end
              end
            end
          end
        end
        require 'fixtures/apollo_database'
        Legion.const_set(:Identity, Module.new) unless defined?(Legion::Identity)
        Legion::Identity.const_set(:Process, Module.new)
        Legion::Identity::Process.define_singleton_method(:db_principal_id) { 999 }
        Legion::Identity::Process.define_singleton_method(:db_identity_id) { 998 }
        Legion::Identity::Process.define_singleton_method(:canonical_name) { 'service-node' }
        Legion::Data::Model::Identity::Principal.insert(id: 42, canonical_name: 'alice', kind: 'human', active: true)
        Legion::Data::Model::Identity::Provider.insert(id: 3, name: 'jwt')
        Legion::Data::Model::Identity::Identity.insert(id: 7, principal_id: 42, provider_id: 3, provider_identity_key: '900', active: true)
        base = { content_type: 'fact', status: 'confirmed', confidence: 0.8, access_scope: 'global',
                 source_agent: 'human', knowledge_domain: 'engineering', source_context: '{}', created_at: Time.now }
        [
          { id: 1, content: 'public evidence' },
          { id: 2, content: 'alice evidence', access_scope: 'private', identity_principal_id: 42 },
          { id: 3, content: 'mallory evidence', access_scope: 'private', identity_principal_id: 99 },
          { id: 4, content: 'server evidence', access_scope: 'private', identity_principal_id: 999 },
          { id: 5, content: 'weak evidence', confidence: 0.2 },
          { id: 6, content: 'excluded producer', source_agent: 'blocked-agent' },
          { id: 7, content: 'unconfirmed evidence', status: 'candidate' },
          { id: 8, content: 'other domain', knowledge_domain: 'other' }
        ].each { |row| Legion::Data::Model::Apollo::Entry.insert(base.merge(row)) }
        input = Legion::JSON.load($stdin.read)
        Legion::Settings[:extensions][:apollo][:query].merge!(input[:query_settings]) if input[:query_settings]
        request_type = Struct.new(:canonical_name, :kind, :principal_id, :source, keyword_init: true)
        http = Rack::MockRequest.new(Legion::Extensions::Apollo::Api)
        before = Legion::Data::Model::Apollo::Entry.order(:id).all.map(&:values)
        responses = input[:requests].map do |options|
          env = { 'CONTENT_TYPE' => 'application/json' }
          if options[:identity]
            canonical = options[:identity] == 'unmapped' ? 'unknown' : 'alice'
            env['legion.principal'] = request_type.new(canonical_name: canonical, kind: :human, principal_id: '900', source: :jwt)
            env['legion.auth'] = { sub: '900' } unless options[:identity] == 'system'
          end
          env[:input] = Legion::JSON.dump(options[:body]) if options.key?(:body)
          env[:input] = options[:raw_body] if options.key?(:raw_body)
          response = http.post(options[:path], env)
          { status: response.status, body: Legion::JSON.load(response.body) }
        end
        state = { responses: responses, before: before, entries: Legion::Data::Model::Apollo::Entry.order(:id).all.map(&:values),
                  expertise: Legion::Data::Model::Apollo::Expertise.count, access_logs: Legion::Data::Model::Apollo::AccessLog.count }
        puts "APOLLO_RESULT=#{Legion::JSON.dump(state)}"
      RUBY
    end
    let(:forged_identity) do
      { identity_principal_id: 99, identity_id: 88, identity_canonical_name: 'mallory',
        requesting_principal_id: 99, principal_id: 99 }
    end
    let(:browse_body) do
      forged_identity.merge(query: '', min_confidence: 0.7, exclude_source_agents: ['blocked-agent'],
                            status: 'confirmed', domain: 'engineering')
    end

    def http_state(requests:, query_settings: nil, **)
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, '-Ilib', '-Ispec', '-e', http_script,
        chdir: File.expand_path('../../../..', __dir__), stdin_data: Legion::JSON.dump({ requests: requests, query_settings: query_settings })
      )
      marker = 'APOLLO_RESULT='
      raise "HTTP identity process failed: #{stderr}\n#{stdout}" unless status.success? && stdout.include?(marker)

      ApolloSpecOutput.parse(stdout)
    end

    it 'honors configured search defaults and explicit zero confidence without accepting forged ownership' do
      requests = [{}, { min_confidence: 0.0 }, { limit: 2, min_confidence: 0.0 }].map do |options|
        { path: '/api/apollo/query', body: forged_identity.merge(query: '', **options) }
      end
      state = http_state(requests: requests, query_settings: { default_limit: 1, default_min_confidence: 0.95 })
      expect(state[:responses]).to all(include(status: 200))
      results = state[:responses].map { |response| response[:body][:entries] }
      expect(results.map(&:length)).to eq([0, 1, 2])
      expect(results.flatten.map { |row| row[:content] } & ['alice evidence', 'mallory evidence', 'server evidence']).to be_empty
    end

    it 'rejects GAIA state for authenticated owners on the general knowledge endpoints' do
      requests = %w[ingest query retrieve traverse].map do |action|
        { path: "/api/apollo/#{action}", identity: 'mapped',
          body: { content: 'synthetic', content_type: 'observation', query: 'synthetic', tags: %w[bond attachment] } }
      end
      state = http_state(requests: requests)
      expect(state[:responses]).to all(include(status: 403, body: include(error: 'private_gaia_state')))
      expect(state[:entries]).to eq(state[:before])
    end

    it 'keeps anonymous, synthesized-system, and unmapped callers global-only despite forged ownership' do
      requests = [nil, 'system', 'unmapped'].map do |identity|
        { path: '/api/apollo/query', body: browse_body.merge(access_scope: 'private'), identity: identity }
      end
      state = http_state(requests: requests)

      expect(state[:responses].map { |response| response[:status] }).to eq([200, 200, 200])
      state[:responses].each do |response|
        expect(response[:body][:entries].map { |entry| entry[:content] }).to eq(['public evidence'])
      end
    end

    it 'reads the authenticated canonical owners private content without admitting a forged owner or process identity' do
      state = http_state(requests: [{ path: '/api/apollo/query', body: browse_body, identity: 'authenticated' }])
      response = state[:responses].first

      expect(response[:status]).to eq(200)
      expect(response[:body][:entries].map { |entry| entry[:content] }).to contain_exactly('public evidence', 'alice evidence')
    end

    it 'denies anonymous restricted writes and invalid scopes without persisting rows or side effects' do
      requests = %w[private team invalid].map do |scope|
        { path: '/api/apollo/ingest', body: forged_identity.merge(content: 'secret', content_type: 'fact', access_scope: scope) }
      end
      state = http_state(requests: requests)

      expect(state[:responses].map { |response| response[:status] }).to eq([403, 403, 400])
      expect(state[:entries]).to eq(state[:before])
      expect(state).to include(expertise: 0, access_logs: 0)
    end

    it 'persists authenticated private ownership and provenance rather than forged body identity' do
      provenance = {
        content: 'new private knowledge', content_type: 'fact', access_scope: 'private',
        source_agent: 'agent-a', source_provider: 'provider-a', source_channel: 'channel-a',
        knowledge_domain: 'engineering', submitted_by: 'original author', submitted_from: 'document:12',
        context: { citation: 'page 4' }
      }
      state = http_state(requests: [{ path: '/api/apollo/ingest', body: provenance.merge(forged_identity), identity: 'authenticated' }])
      response = state[:responses].first
      entry = state[:entries].find { |row| row[:id] == response[:body][:entry_id] }

      expect(response[:status]).to eq(201)
      expect(entry).to include(provenance.except(:context).merge(identity_principal_id: 42, identity_id: 7,
                                                                 identity_canonical_name: 'alice'))
      expect(Legion::JSON.load(entry[:source_context])).to include(citation: 'page 4')
      expect(state).to include(expertise: 1, access_logs: 1)
    end

    it 'persists anonymous global content without inheriting the receiving process identity' do
      state = http_state(requests: [{ path: '/api/apollo/ingest',
                                      body: forged_identity.merge(content: 'new public knowledge', content_type: 'fact') }])
      response = state[:responses].first
      entry = state[:entries].find { |row| row[:id] == response[:body][:entry_id] }

      expect(response[:status]).to eq(201)
      expect(entry).to include(content: 'new public knowledge', access_scope: 'global',
                               identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil)
    end

    it 'hides foreign deprecation targets and leaves their persisted contents unchanged' do
      state = http_state(requests: [
                           { path: '/api/apollo/entries/2/deprecate' },
                           { path: '/api/apollo/entries/3/deprecate', identity: 'authenticated',
                             body: forged_identity.merge(reason: 'forged ownership') }
                         ])

      expect(state[:responses]).to all(include(status: 404, body: hash_including(error: 'entry_not_found')))
      expect(state[:entries]).to eq(state[:before])
    end

    it 'retains owner deprecation and JSON errors for missing bodies and malformed JSON' do
      state = http_state(requests: [
                           { path: '/api/apollo/entries/2/deprecate', identity: 'authenticated' },
                           { path: '/api/apollo/query' },
                           { path: '/api/apollo/query', raw_body: '{' }
                         ])

      expect(state[:responses].map { |response| response[:status] }).to eq([200, 400, 400])
      entry = state[:entries].find { |row| row[:id] == 2 }
      expect(entry[:status]).to eq('archived')
      expect(Legion::JSON.load(entry[:source_context])).to include(deprecation_reason: 'deprecated via API')
      expect(state[:responses][1][:body]).to have_key(:error)
      expect(state[:responses][2][:body]).to have_key(:error)
    end
  end
end
