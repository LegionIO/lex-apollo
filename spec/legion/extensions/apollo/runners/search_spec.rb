# frozen_string_literal: true

require 'sequel'
require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'legion/extensions/apollo/runners/search'

RSpec.describe Legion::Extensions::Apollo::Runners::Search, :apollo_database do
  let(:storage) { Object.new.extend(Legion::Extensions::Apollo::Helpers::Storage) }
  let(:provenance) do
    { space_id: 'a' * 64, dimensions: 2, provider: 'test', model: 'embedding', instance: 'local',
      model_revision: nil, identity_source: 'instance', task: 'document',
      prefixes: { document: '', query: '' }, normalization: 'none' }
  end

  def insert_entry(vector: [1.0, 0.0], vector_provenance: provenance, tags: [], **attributes)
    Legion::Data::Model::Apollo::Entry.insert({ content: 'entry', content_type: 'fact', confidence: 0.9,
                                 status: 'confirmed', access_scope: 'global',
                                 embedding: storage.send(:storage_serialize_embedding, vector: vector),
                                 embedding_space_id: vector_provenance&.dig(:space_id),
                                 embedding_dimensions: vector_provenance&.dig(:dimensions),
                                 embedding_provenance: storage.send(:storage_serialize_provenance, provenance: vector_provenance),
                                 tags: storage.send(:storage_serialize_tags, tags: tags) }.merge(attributes))
  end

  def search(**filters)
    described_class.semantic_search(embedding: [1.0, 0.0], provenance: provenance.merge(task: 'query'), **filters).fetch(:entries)
  end

  it 'ranks every eligible row before taking top-k and preserves native ids and decoded tags' do
    12.times { insert_entry(vector: [0.0, 1.0]) }
    winner = insert_entry(tags: ['best'])
    tied = insert_entry(tags: ['tie'])

    results = search(limit: 2)
    expect(results.map { |row| row[:id] }).to eq([winner, tied])
    expect(results.map { |row| row[:distance] }).to eq([0.0, 0.0])
    expect(results.first[:tags]).to eq(['best'])
  end

  it 'excludes superseded and expired rows before taking the nearest match' do
    insert_entry(is_latest: false)
    insert_entry(forget_reason: 'withdrawn')
    insert_entry(status: 'archived')
    insert_entry(expires_at: Time.now - 60)
    current = insert_entry(vector: [0.8, 0.6], expires_at: Time.now + 60)

    expect(search(limit: 1)).to contain_exactly(include(id: current))
  end

  it 'excludes private GAIA and previously promoted relationship rows before semantic ranking' do
    [%w[gaia response-attribution], %w[gaia_lifecycle], %w[partner preference], %w[self-knowledge behavior],
     %w[bond calibration], %w[theory_of_mind agent_model], %w[trust trust_entry], %w[social_graph reputation],
     %w[partner:one], %w[gaia-calibration], %w[partnerinteraction]].each do |tags|
      insert_entry(tags: tags)
    end
    insert_entry(tags: ['owner:example'], access_scope: 'private', identity_principal_id: 11)
    insert_entry(tags: [' Partner:example '])
    insert_entry(tags: ["a#{'a' * 62}"])
    insert_entry(tags: ["i:#{'1' * 62}"])
    insert_entry(source_channel: 'gaia', access_scope: 'private', identity_principal_id: 11)
    public_entry = insert_entry(vector: [0.8, 0.6], tags: %w[bond finance])

    [nil, 0, 11].each do |principal|
      expect(search(requesting_principal_id: principal, limit: 1).map { |row| row[:id] }).to eq([public_entry])
    end
  end

  it 'applies status, confidence, domain, source and visibility filters before top-k' do
    insert_entry(confidence: 0.1, knowledge_domain: 'facts')
    insert_entry(status: 'archived', knowledge_domain: 'facts')
    insert_entry(knowledge_domain: 'other')
    insert_entry(knowledge_domain: 'facts', source_agent: 'excluded')
    insert_entry(knowledge_domain: 'facts', access_scope: 'private', identity_principal_id: 22)
    winner = insert_entry(vector: [0.8, 0.6], knowledge_domain: 'facts')

    results = search(limit: 1, min_confidence: 0.5, domain: 'facts', exclude_source_agents: ['excluded'], requesting_principal_id: 11)
    expect(results.map { |row| row[:id] }).to eq([winner])
    expect(results.first[:distance]).to be_within(0.00001).of(0.2)
  end

  it 'ranks contradiction candidates within the exact scope and owner before limiting' do
    insert_entry(access_scope: 'global')
    insert_entry(access_scope: 'private', identity_principal_id: 22)
    insert_entry(access_scope: 'team', identity_principal_id: 11)
    own = insert_entry(vector: [0.8, 0.6], access_scope: 'private', identity_principal_id: 11)

    results = described_class.semantic_search(embedding: [1.0, 0.0], provenance: provenance,
                                              limit: 1, access_scope: 'private', identity_principal_id: 11).fetch(:entries)
    expect(results).to contain_exactly(include(id: own, access_scope: 'private', identity_principal_id: 11))
  end
  it 'honors private ownership, identity ownership and team membership without exposing other owners' do
    global = insert_entry
    private_entry = insert_entry(access_scope: 'private', identity_principal_id: 11)
    identity = Legion::Data::Model::Identity::Identity.insert(principal_id: 11)
    identity_entry = insert_entry(access_scope: 'private', identity_id: identity)
    team = insert_entry(access_scope: 'team', identity_principal_id: 22)
    Legion::Data::Model::Identity::GroupMembership.multi_insert([{ principal_id: 11, group_id: 1 }, { principal_id: 22, group_id: 1 }])
    insert_entry(access_scope: 'private', identity_principal_id: 22)
    insert_entry(access_scope: 'team', identity_principal_id: 33)
    insert_entry(access_scope: 'private')

    expect(search(requesting_principal_id: 11).map { |row| row[:id] }).to eq([global, private_entry, identity_entry, team])
    expect(search(requesting_principal_id: 0).map { |row| row[:id] }).to eq([global])
  end

  it 'requires active identities and current membership for both sides of a shared team' do
    inactive = Legion::Data::Model::Identity::Identity.insert(principal_id: 11, active: false)
    alias_id = Legion::Data::Model::Identity::Identity.insert(principal_id: 11, active: true)
    insert_entry(access_scope: 'private', identity_id: inactive)
    insert_entry(access_scope: 'private', identity_id: alias_id, identity_principal_id: 22)
    insert_entry(access_scope: 'team', identity_principal_id: 22)
    insert_entry(access_scope: 'team', identity_principal_id: 33)
    insert_entry(access_scope: 'team', identity_principal_id: 44)
    Legion::Data::Model::Identity::GroupMembership.insert(principal_id: 11, group_id: 1)
    Legion::Data::Model::Identity::GroupMembership.insert(principal_id: 22, group_id: 1, expires_at: Time.now - 60)
    Legion::Data::Model::Identity::GroupMembership.insert(principal_id: 33, group_id: 1, status: 'stale')
    Legion::Data::Model::Identity::GroupMembership.insert(principal_id: 11, group_id: 2, status: 'expired')
    Legion::Data::Model::Identity::GroupMembership.insert(principal_id: 44, group_id: 2)

    expect(search(requesting_principal_id: 11)).to be_empty
  end

  it 'filters previously promoted private context before limiting results' do
    insert_entry(source_context: Legion::JSON.dump({ nested: [{ gaia_private: true }] }))
    insert_entry(source_context: Legion::JSON.dump({ matches: [{ incognito: true }] }))
    insert_entry(source_context: Legion::JSON.dump({ context: { 'gaia:advisory' => {} } }))
    public_entry = insert_entry(vector: [0.8, 0.6], source_context: Legion::JSON.dump({ gaia_private: false }))
    expect(search(limit: 1)).to contain_exactly(include(id: public_entry))
  end

  it 'matches any and all tags safely with quoted values' do
    quoted = "x'); DROP TABLE apollo_entries; --"
    both = insert_entry(tags: ['ruby', quoted])
    one = insert_entry(tags: ['ruby'])
    insert_entry(tags: ['else'])
    insert_entry(tags: [])

    %i[any all].each do |mode|
      expected = mode == :all ? [both] : [both, one]
      expect(search(tags: ['ruby', quoted], tag_match: mode).map { |row| row[:id] }).to eq(expected)
    end
  end

  it 'generates PostgreSQL distance and graph queries with the same model scopes' do
    # Generate the PostgreSQL dialect without requiring a running server.
    script = <<~'RUBY'
      require 'legion/extensions/apollo'
      database = Sequel.mock(host: :postgres, server_version: 170000)
      database.extension(:pg_array, :pg_json)
      Legion::Data::Connection.sequel = database
      Sequel::Model.db = database
      Legion::Settings[:data][:connected] = true
      require 'legion/data/models/apollo/entries'
      require 'legion/data/models/apollo/relation'
      require 'legion/data/models/identity/identity'
      require 'legion/data/models/identity/group_memberships'
      provenance = Legion::JSON.load($stdin.read)
      Legion::Extensions::Apollo::Runners::Search.semantic_search(
        embedding: [1.0, 0.0], provenance: provenance, limit: 2, tags: ["quoted'entry"], requesting_principal_id: 19
      )
      search = database.sqls.last
      Legion::Extensions::Apollo::Runners::Knowledge.handle_traverse(entry_id: 'fixture', requesting_principal_id: 19)
      puts "APOLLO_RESULT=#{Legion::JSON.dump({ search: search, graph: database.sqls.last })}"
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script, stdin_data: Legion::JSON.dump(provenance.merge(task: 'query')))
    expect(status).to be_success, stderr
    statements = ApolloSpecOutput.parse(stdout)
    expect(statements[:search]).to include('AS MATERIALIZED', 'vector_dims', 'vector_norm', "quoted''entry", 'identity_group_memberships')
    expect(statements[:search]).to match(/jsonb_path_exists.*embedding <=> CAST.*LIMIT 2/m)
    expect(statements[:search]).to match(/is_latest.*expires_at.*embedding <=> CAST.*LIMIT 2/m)
    expect(statements[:graph]).to include('WITH RECURSIVE', 'row_number()', 'identity_group_memberships')
    expect(statements[:graph].scan('gaia_private').size).to eq(2)
  end

  it 'excludes legacy, different-space, inconsistent and malformed vectors without comparison' do
    insert_entry(vector_provenance: nil)
    insert_entry(vector_provenance: provenance.merge(space_id: 'b' * 64))
    insert_entry(vector: [1.0], vector_provenance: provenance.merge(dimensions: 1))
    insert_entry(vector: [1.0])
    insert_entry(vector: [0.0, 0.0])
    insert_entry(embedding: 'broken')
    insert_entry(vector_provenance: provenance.merge(space_id: 'b' * 64), embedding_space_id: provenance[:space_id])
    valid = insert_entry(vector: [0.8, 0.6])

    expect(search(limit: 1).map { |row| row[:id] }).to eq([valid])
  end

  it 'rejects a query without valid provenance rather than searching a guessed vector space' do
    expect { described_class.semantic_search(embedding: [1.0, 0.0], provenance: nil) }.to raise_error(ArgumentError)
    expect { search(limit: 0) }.to raise_error(ArgumentError)
  end

  it 'returns the successful result envelope with an accurate count' do
    winner = insert_entry
    expect(described_class.semantic_search(embedding: [1.0, 0.0], provenance: provenance))
      .to include(success: true, count: 1, entries: [include(id: winner)])
  end

  it 'raises for malformed stored tags instead of reporting an empty successful search' do
    insert_entry(tags: ['valid'])
    id = insert_entry
    Legion::Data::Model::Apollo::Entry.where(id: id).update(tags: 'malformed')
    expect { search }.to raise_error(Legion::JSON::ParseError)
  end
end
