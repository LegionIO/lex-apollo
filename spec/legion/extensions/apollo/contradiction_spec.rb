# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/runners/contradictions'

RSpec.describe Legion::Extensions::Apollo::Runners::Contradictions do
  before { Legion::Extensions::Apollo::Helpers::PendingContradictions.drain! }

  after { Legion::Extensions::Apollo::Helpers::PendingContradictions.drain! }

  it 'queues entry IDs and consumes them after successful scanning' do
    allow(described_class).to receive(:contradictions_detect).and_return(success: true, contradictions: [])

    queued = described_class.enqueue(entry_id: 41)
    result = described_class.scan_pending_contradictions

    expect(queued).to include(success: true, queued: true, entry_id: 41, pending: 1)
    expect(result).to eq(success: true, processed: 1, failed: 0)
    expect(described_class).to have_received(:contradictions_detect).with(entry_id: 41)
    expect(described_class.scan_pending_contradictions).to eq(success: true, processed: 0, failed: 0)
  end

  it 'surfaces programming errors and retains the rest of the shared batch' do
    hosted = Object.new.extend(described_class)
    hosted.enqueue(entry_id: 41)
    described_class.enqueue(entry_id: 42)
    allow(described_class).to receive(:contradictions_detect).and_raise(NoMethodError, 'bug')
    expect { described_class.scan_pending_contradictions }.to raise_error(NoMethodError, 'bug')
    expect(Legion::Extensions::Apollo::Helpers::PendingContradictions.drain!).to eq([41, 42])
  end

  it 'does not send a legacy private seed to a classifier', :apollo_database do
    hidden = Legion::Data::Model::Apollo::Entry.insert(content: 'hidden', tags: '["partner"]', status: 'confirmed')
    expect(Legion::Extensions::Apollo::Runners::Search).not_to receive(:semantic_search)
    expect(Legion::LLM).not_to receive(:structured)
    described_class.enqueue(entry_id: hidden)
    expect(described_class.scan_pending_contradictions).to include(success: true, processed: 1)
  end

  it 'applies minimum confidence before presenting a similar entry to the classifier', :apollo_database do
    embedding = ApolloSpecEmbedding.result
    attributes = { status: 'confirmed', tags: '[]', embedding: Legion::JSON.dump(embedding[:vector]),
                   embedding_dimensions: 2, embedding_space_id: embedding[:embedding_provenance][:space_id],
                   embedding_provenance: Legion::JSON.dump(embedding[:embedding_provenance]) }
    seed = Legion::Data::Model::Apollo::Entry.insert(attributes.merge(content: 'seed', confidence: 0.9))
    Legion::Data::Model::Apollo::Entry.insert(attributes.merge(content: 'weak', confidence: 0.3))
    allow(Legion::LLM).to receive(:started?).and_return(true)
    allow(Legion::LLM).to receive(:structured).and_return(data: { contradicts: false })
    Legion::Settings.with_overlay(extensions: { apollo: { contradiction: { min_confidence: 0.5 } } }) do
      described_class.enqueue(entry_id: seed)
      expect(described_class.scan_pending_contradictions).to include(success: true)
      expect(Legion::LLM).not_to have_received(:structured)
    end
    Legion::Settings.with_overlay(extensions: { apollo: { contradiction: { min_confidence: 0.0 } } }) do
      described_class.enqueue(entry_id: seed)
      expect(described_class.scan_pending_contradictions).to include(success: true)
      expect(Legion::LLM).to have_received(:structured).once
    end
  end

  it 'requeues failed entries while consuming independent successful work' do
    allow(described_class).to receive(:contradictions_detect) do |entry_id:|
      raise Sequel::Error, 'temporary database failure' if entry_id == 41

      { success: true, contradictions: [] }
    end
    described_class.enqueue(entry_id: 41)
    described_class.enqueue(entry_id: 42)

    first = described_class.scan_pending_contradictions

    expect(first).to eq(success: false, processed: 1, failed: 1)
    expect(described_class.scan_pending_contradictions).to eq(success: false, processed: 0, failed: 1)

    allow(described_class).to receive(:contradictions_detect).and_return(success: true, contradictions: [])

    expect(described_class.scan_pending_contradictions).to eq(success: true, processed: 1, failed: 0)
  end
end
