# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/helpers/reference_evidence'

RSpec.describe Legion::Extensions::Apollo::Helpers::ReferenceEvidence do
  let(:scope) { Digest::SHA256.hexdigest('local-only') }
  let(:first) { Object.new.freeze }
  let(:second) { Object.new.freeze }

  let(:matcher) do
    lambda do |scope:, reference:, cues:, **|
      expect(cues).to eq(%w[storage backups])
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
    described_class.reference_evidence(scope: scope, references: references, cues: %w[storage backups], **, &matcher)
  end

  it 'uses the caller-supplied matcher without discovering a provider or publishing a runner function' do
    calls = []
    response = described_class.reference_evidence(scope: scope, references: [first, second], cues: ['storage']) do |**input|
      calls << input
      []
    end
    expect(response).to eq([])
    expect(calls).to eq([{ scope: scope, reference: first, cues: ['storage'] },
                         { scope: scope, reference: second, cues: ['storage'] }])
    expect(described_class.public_instance_methods(false)).to be_empty
    expect(Legion::Extensions::Apollo::GaiaIntegration).not_to respond_to(:reference_evidence)
  end

  it 'does not yield a reference when the caller is over budget' do
    expect { |probe| described_class.reference_evidence(scope: scope, references: [first] * 17, cues: ['storage'], &probe) }.not_to yield_control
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
      expect(Legion::Extensions::Apollo::GaiaIntegration.publishable?(insight: row.merge(confidence: 0.99, novelty: 0.99))).to be(false)
    end
  end

  it 'abstains when scope, approval, provider or the local search budget is missing' do
    expect(lookup(references: [])).to be_empty
    expect(lookup(references: [first] * 17)).to be_empty
    expect(lookup(scope: '0' * 64)).to be_empty
    expect(lookup(limit: 0)).to be_empty
    expect(lookup(limit: nil)).to be_empty
    expect(lookup(limit: 50).size).to eq(3)
    expect(lookup(references: [Object.new])).to be_empty
    expect(described_class.reference_evidence(scope: scope, references: [first], cues: %w[storage])).to be_empty
  end
end
