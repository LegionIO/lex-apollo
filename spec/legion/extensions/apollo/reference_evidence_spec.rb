# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/gaia_integration/reference_evidence'

RSpec.describe Legion::Extensions::Apollo::GaiaIntegration do
  let(:scope) { Digest::SHA256.hexdigest('local-only') }
  let(:reference_class) { Class.new }
  let(:matcher) { Class.new }
  let(:first) { reference_class.new.freeze }
  let(:second) { reference_class.new.freeze }

  before do
    stub_const('Legion::Apollo::Local::Reference', reference_class)
    stub_const('Legion::Extensions::Knowledge::Helpers::LocalReference', matcher)
    allow(matcher).to receive(:matches) do |scope:, reference:, **|
      next [] unless scope == self.scope

      if reference.equal?(first)
        [passage(document: 'first', line: 1, cues: %w[storage]),
         passage(document: 'first', line: 2, cues: %w[storage backups]),
         passage(document: 'first', line: 3, cues: %w[backups])]
      elsif reference.equal?(second)
        [passage(document: 'second', line: 1, cues: %w[storage])]
      else
        []
      end
    end
  end

  def passage(document:, line:, cues:, **)
    { id: Digest::SHA256.hexdigest("#{document}/#{line}"), document_id: Digest::SHA256.hexdigest(document),
      line: line, section: 1, paragraph: line, offset: 0, excerpt: cues.join(' '), matched_cues: cues }
  end

  def lookup(scope: self.scope, references: [first, second], **)
    described_class.reference_evidence(scope: scope, references: references, cues: %w[storage backups], **)
  end

  it 'ranks cue coverage and rarity deterministically without counting duplicate references twice' do
    rows = lookup
    expect(rows).to eq(lookup(references: [second, first, first]))
    expect(rows.size).to eq(3)
    expect(rows[0]).to include(score: 1.0, line: 2, excerpt: 'storage backups')
    expect(rows[1][:excerpt]).to eq('backups')
    expect(rows[2][:excerpt]).to eq('storage')
    expect(rows[1][:score]).to be > rows[2][:score]
    expect(lookup(limit: 1)).to eq(rows.first(1))
  end

  it 'keeps findings ineligible for insight publication and never retrieves from the service' do
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:retrieve_relevant)
    lookup.each do |row|
      expect(row[:gaia_private]).to be(true)
      expect(described_class.publishable?(insight: row.merge(confidence: 0.99, novelty: 0.99))).to be(false)
    end
  end

  it 'abstains when scope, approval, provider or the local search budget is missing' do
    expect(lookup(references: [])).to be_empty
    expect(lookup(references: [first] * 17)).to be_empty
    expect(lookup(scope: '0' * 64)).to be_empty
    expect(lookup(limit: 0)).to be_empty
    expect(lookup(limit: nil)).to be_empty
    expect(lookup(limit: 50).size).to eq(3)
    hide_const('Legion::Extensions::Knowledge::Helpers::LocalReference')
    expect(lookup).to be_empty
  end
end
