# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'rack/mock'
require 'legion/extensions/apollo/api'

RSpec.describe 'Apollo data readiness' do
  it 'stops selecting the database after the real connection shuts down while model classes remain loaded' do
    script = <<~'RUBY'
      require 'legion/extensions/apollo'
      require 'legion/extensions/apollo/api'
      require 'rack/mock'
      require 'fixtures/apollo_database'
      api = Rack::MockRequest.new(Legion::Extensions::Apollo::Api)
      knowledge = Legion::Extensions::Apollo::Runners::Knowledge
      before = { connected: knowledge.data_connected?, health: Legion::JSON.load(api.get('/api/apollo/health').body),
                 query: knowledge.handle_query(query: '') }
      Legion::Data::Connection.shutdown
      after = { connected: knowledge.data_connected?, loaded: !defined?(Legion::Data::Model::Apollo::Entry).nil?,
                health: Legion::JSON.load(api.get('/api/apollo/health').body), query: knowledge.handle_query(query: ''),
                client: Legion::Extensions::Apollo::Client.new.query_knowledge(query: 'fixture'),
                stats: Legion::Extensions::Apollo::Api.stats_payload }
      puts "APOLLO_RESULT=#{Legion::JSON.dump({ before: before, after: after })}"
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-Ispec', '-e', script)
    expect(status).to be_success, stderr
    outcome = ApolloSpecOutput.parse(stdout)
    expect(outcome[:before]).to include(connected: true, health: { status: 'ok', data_available: true }, query: include(success: true))
    expect(outcome[:after]).to include(connected: false, loaded: true, health: { status: 'degraded', data_available: false },
                                       query: { success: false, error: 'apollo_data_not_available' },
                                       client: include(action: 'query'), stats: { error: 'apollo_data_not_available' })
  end

  it 'does not treat a required model file as a usable model when its table is missing' do
    script = <<~'RUBY'
      require 'legion/extensions/apollo'
      Legion::Data::Connection.sequel = Sequel.sqlite
      Sequel::Model.db = Legion::Data::Connection.sequel
      Legion::Data::Models.define_singleton_method(:models) { %w[apollo/entries apollo/expertise] }
      Legion::Data::Models.load
      Legion::Settings[:data][:connected] = true
      response = Legion::Extensions::Apollo::Runners::Knowledge.handle_query(query: '')
      data = { loaded_files: Legion::Data::Models.loaded_models, response: response,
               client: Legion::Extensions::Apollo::Client.new.query_knowledge(query: 'fixture') }
      Legion::Data::Connection.shutdown
      puts "APOLLO_RESULT=#{Legion::JSON.dump(data)}"
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script)
    expect(status).to be_success, stderr
    expect(ApolloSpecOutput.parse(stdout)).to include(
      loaded_files: include('apollo/entries'), response: { success: false, error: 'apollo_data_not_available' },
      client: include(action: 'query')
    )
  end

  it 'uses transport for disconnected requests and blocks service writes and reads before provider access', :apollo_database do
    request = Legion::Extensions::Apollo::Runners::Request
    message = instance_double(Legion::Extensions::Apollo::Transport::Messages::Query, publish!: { accepted: true })
    allow(request).to receive(:transport_session_open?).and_return(true)
    expect(Legion::Extensions::Apollo::Transport::Messages::Query).to receive(:new).with(hash_including(query: 'fixture')).and_return(message)
    expect(Legion::Extensions::Apollo::Runners::Embedding).not_to receive(:generate)
    expect(Legion::Extensions::Apollo::Runners::Embedding).not_to receive(:document)
    expect(Legion::Data::Model::Apollo::Entry).not_to receive(:where)
    expect(Legion::Data::Model::Apollo::Entry).not_to receive(:exclude)
    expect(Legion::Data::Model::Apollo::Entry).not_to receive(:select)
    Legion::Settings.with_overlay(data: { connected: false }) do
      expect(request.query(text: 'fixture')).to include(success: true, dispatched: :transport)
      expect(Legion::Extensions::Apollo::Runners::Knowledge.handle_ingest(content: 'fixture')).to include(error: 'apollo_data_not_available')
      expect(Legion::Extensions::Apollo::Runners::Knowledge.retrieve_relevant(query: 'fixture')).to include(error: 'apollo_data_not_available')
      expect(Legion::Extensions::Apollo::Runners::Maintenance.run_decay_cycle).to include(success: false, error: 'apollo_data_not_available')
      expect(Legion::Extensions::Apollo::Runners::Expertise.aggregate).to include(success: false, error: 'apollo_data_not_available')
      expect(Legion::Extensions::Apollo::GaiaIntegration.handle_mesh_departure(agent_id: 'test')).to be_nil
      embedding = ApolloSpecEmbedding.result
      expect(Legion::Extensions::Apollo::Runners::Search.semantic_search(embedding: embedding[:vector], provenance: embedding[:embedding_provenance]))
        .to include(success: false, error: 'apollo_data_not_available')
    end
  end

  it 'does not turn a disconnect during embedding generation into a successful empty search', :apollo_database do
    embedding = ApolloSpecEmbedding.result(task: :query)
    allow(Legion::Extensions::Apollo::Runners::Embedding).to receive(:generate)
      .and_return(vector: embedding[:vector], provenance: embedding[:embedding_provenance])
    allow(Legion::Extensions::Apollo::Runners::Search).to receive(:data_connected?).and_return(false)
    expect(Legion::Data::Model::Apollo::Entry).not_to receive(:select)
    knowledge = Legion::Extensions::Apollo::Runners::Knowledge
    expect(knowledge.handle_query(query: 'fixture')).to include(success: false, error: 'apollo_data_not_available')
    expect(knowledge.retrieve_relevant(query: 'fixture')).to include(success: false, error: 'apollo_data_not_available')
  end

  it 'grants only global or direct ownership when alias and team membership models are absent', :apollo_database do
    global = Legion::Data::Model::Apollo::Entry.insert(content: 'public', confidence: 0.9, status: 'confirmed')
    owned = Legion::Data::Model::Apollo::Entry.insert(content: 'own', confidence: 0.9, status: 'confirmed', access_scope: 'private', identity_principal_id: 4)
    Legion::Data::Model::Apollo::Entry.insert(content: 'alias', confidence: 0.9, status: 'confirmed', access_scope: 'private', identity_id: 4)
    Legion::Data::Model::Apollo::Entry.insert(content: 'team', confidence: 0.9, status: 'confirmed', access_scope: 'team', identity_principal_id: 4)
    hide_const('Legion::Data::Model::Identity::Identity')
    hide_const('Legion::Data::Model::Identity::GroupMembership')

    response = Legion::Extensions::Apollo::Runners::Knowledge.handle_query(query: '', requesting_principal_id: 4)
    expect(response[:entries].map { |entry| entry[:id] }).to contain_exactly(global, owned)
  end
end
