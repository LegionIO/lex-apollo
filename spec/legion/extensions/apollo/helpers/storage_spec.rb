# frozen_string_literal: true

require 'sequel'
require 'spec_helper'
require 'legion/extensions/apollo/helpers/storage'

RSpec.describe Legion::Extensions::Apollo::Helpers::Storage, :apollo_database do
  let(:provenance) do
    { space_id: 'a' * 64, dimensions: 2, provider: 'test', model: 'embedding', instance: 'local',
      model_revision: nil, identity_source: 'instance', task: 'document',
      prefixes: { document: '', query: '' }, normalization: 'none' }
  end

  let(:host) { Object.new.extend(described_class) }

  it 'filters any and all tags safely with quoted values' do
    quoted = "x'); DROP TABLE apollo_entries; --"
    both = Legion::Data::Model::Apollo::Entry.insert(tags: Legion::JSON.dump(['ruby', quoted]))
    one = Legion::Data::Model::Apollo::Entry.insert(tags: Legion::JSON.dump(['ruby']))
    Legion::Data::Model::Apollo::Entry.insert(tags: Legion::JSON.dump(['else']))
    Legion::Data::Model::Apollo::Entry.insert(tags: '[]')

    %i[any all].each do |mode|
      expected = mode == :all ? [both] : [both, one]
      entries = Legion::Data::Model::Apollo::Entry.where(host.send(:storage_tag_filter, tags: ['ruby', quoted], tag_match: mode))
      expect(entries.order(:id).select_map(:id)).to eq(expected)
    end
  end

  it 'raises when tag filtering encounters malformed persisted JSON' do
    Legion::Data::Model::Apollo::Entry.insert(tags: 'malformed')
    entries = Legion::Data::Model::Apollo::Entry.where(host.send(:storage_tag_filter, tags: ['ruby'], tag_match: :any))
    expect { entries.all }.to raise_error(Sequel::DatabaseError)
  end

  it 'raises for malformed JSON and non-array tag values' do
    expect { host.send(:storage_deserialize_tags, tags: 'malformed') }.to raise_error(Legion::JSON::ParseError)
    expect { host.send(:storage_deserialize_tags, tags: '{"tag":"ruby"}') }.to raise_error(ArgumentError)
  end

  it 'round trips SQLite arrays and provenance without PostgreSQL types' do
    tags = ['comma,value', 'quote"value', 'unicode λ']
    expect(host.send(:storage_deserialize_tags, tags: host.send(:storage_serialize_tags, tags: tags))).to eq(tags)
    encoded = host.send(:storage_serialize_provenance, provenance: provenance)
    expect(Legion::JSON.load(encoded)).to eq(provenance)
    expect(host.send(:storage_serialize_embedding, vector: nil)).to be_nil
    expect(host.send(:storage_serialize_provenance, provenance: nil)).to be_nil
  end
end
