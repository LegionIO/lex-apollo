# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/helpers/entry_visibility'

RSpec.describe Legion::Extensions::Apollo::Helpers::EntryVisibility do
  let(:policy) { Object.new.extend(described_class) }

  it 'rejects private markers through nested content, writeback metadata and enrichment keys' do
    [{ 'incognito' => true }, { gaia_private: true }, { 'gaia:partner_model' => {} },
     { 'gaia:system_prompt' => 'fixture' }, { 'gaia:advisory' => {} }].each do |marker|
      expect(policy.send(:entry_restricted?, payload: { matches: [{ context: marker }] })).to be(true)
    end
    expect(policy.send(:entry_restricted?, payload: { metadata: { gaia_private: false }, context: { request_id: 'public' } })).to be(false)
  end

  it 'fails closed on cyclic data without exposing helper methods to the runner builder' do
    record = {}
    record[:context] = [record]
    expect(policy.send(:entry_restricted?, payload: record)).to be(true)
    expect(described_class.public_instance_methods(false)).to be_empty
  end

  it 'rejects unchecked layers at the configured depth and refuses to widen the depth ceiling' do
    allow(Legion::Extensions::Apollo).to receive(:settings).and_return(visibility: { max_envelope_depth: 2 })
    expect(policy.send(:entry_restricted?, payload: { context: { source: 'public' } })).to be(false)
    expect(policy.send(:entry_restricted?, payload: { context: { matches: [] } }, remaining: 200)).to be(true)
    expect(policy.send(:entry_restricted?, payload: { context: { matches: [{ gaia_private: true }] } })).to be(true)
    allow(Legion::Extensions::Apollo).to receive(:settings).and_return(visibility: { max_envelope_depth: 101 })
    expect { policy.send(:entry_restricted?, payload: {}) }.to raise_error(ArgumentError, /max_envelope_depth/)
  end

  it 'agrees on incoming and persisted records while allowing unrelated private knowledge' do
    records = [
      { access_scope: 'local' }, { source_channel: 'gaia', access_scope: 'private' },
      { source_channel: 'Gaia', access_scope: 'team' }, { tags: %w[bond communication_pattern] },
      { tags: ['gaia-lifecycle'] }, { tags: ['owner:fixture'] }, { tags: ["i#{'1' * 62}"] }
    ]
    allowed = [{ tags: %w[bond finance] }, { access_scope: 'private', source_channel: 'research' }]
    Sequel.sqlite do |database|
      database.create_table(:apollo_entries) do
        primary_key :id
        String :tags
        String :source_channel
        String :access_scope
      end
      entries = database[:apollo_entries]
      (records + allowed).each do |entry|
        expect(policy.send(:entry_restricted?, payload: entry)).to eq(records.include?(entry))
        entries.insert(entry.merge(tags: Legion::JSON.dump(Array(entry[:tags]))))
      end
      visible = policy.send(:visible_entries, dataset: entries)
      expect(visible.order(:id).select_map(:id)).to eq([records.size + 1, records.size + 2])
    end
  end
end
