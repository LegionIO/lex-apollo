# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/helpers/confidence'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/runners/maintenance'

RSpec.describe Legion::Extensions::Apollo::Runners::Maintenance do
  let(:runner) { described_class }

  it 'retains client action envelopes without claiming completed service mutations when data is unavailable' do
    results = [runner.force_decay(factor: 0.5), runner.archive_stale(days: 90),
               runner.resolve_dispute(entry_id: 'uuid-123', resolution: :keep)]

    expect(results.map { |result| result[:action] }).to eq(%i[force_decay archive_stale resolve_dispute])
    expect(results).to all(satisfy { |result| !result.key?(:success) })
  end

  describe '#run_decay_cycle' do
    let(:host) { runner }

    context 'when Legion::Data is not available' do
      it 'returns an explicit unavailable error' do
        expect(host.run_decay_cycle).to include(success: false, decayed: 0, archived: 0,
                                                error: 'apollo_data_not_available')
      end
    end

    context 'with SQLite records spanning a batch boundary', :apollo_database do
      it 'decays all eligible rows without skipping records as archived rows leave the batch scope' do
        old = Time.now - (30 * 86_400)
        501.times { Legion::Data::Model::Apollo::Entry.insert(status: 'candidate', confidence: 0.01, created_at: old) }
        retained = Legion::Data::Model::Apollo::Entry.insert(status: 'confirmed', confidence: 1.0, created_at: old)
        young = Legion::Data::Model::Apollo::Entry.insert(status: 'candidate', confidence: 0.01, created_at: Time.now)

        expect(host.run_decay_cycle(alpha: 0.3, min_confidence: 0.05)).to include(decayed: 502, archived: 501)
        expect(Legion::Data::Model::Apollo::Entry.where(status: 'archived').count).to eq(501)
        expect(Legion::Data::Model::Apollo::Entry[id: retained][:confidence]).to be_between(0.9, 1.0).exclusive
        expect(Legion::Data::Model::Apollo::Entry[id: young].values).to include(status: 'candidate', confidence: 0.01)
      end

      it 'applies the configured SQLite page size and rejects zero before iterating' do
        3.times { Legion::Data::Model::Apollo::Entry.insert(status: 'candidate', confidence: 0.5, created_at: Time.now - (30 * 86_400)) }
        statements = []
        logger = Object.new
        logger.define_singleton_method(:info) { |statement| statements << statement }
        Legion::Data::Model::Apollo::Entry.db.loggers << logger
        Legion::Settings.with_overlay(extensions: { apollo: { maintenance: { decay_page_size: 2 } } }) do
          expect(host.run_decay_cycle).to include(success: true, decayed: 3)
        end
        # Sequel verifies the end of the filtered scan with one empty page.
        expect(statements.grep(/SELECT .*ORDER BY .*LIMIT 2/).length).to eq(3)
        Legion::Settings.with_overlay(extensions: { apollo: { maintenance: { decay_page_size: 0 } } }) do
          expect { host.run_decay_cycle }.to raise_error(ArgumentError, /decay_page_size/)
        end
      end

      it 'applies approximately one day of power-law decay across 24 hourly cycles' do
        start_time = Time.now
        initial_confidence = 0.5
        entry_id = Legion::Data::Model::Apollo::Entry.insert(
          status: 'confirmed', confidence: initial_confidence, created_at: start_time - (8 * 86_400)
        )

        24.times do |hour|
          allow(Time).to receive(:now).and_return(start_time + (hour * 3600))
          expect(host.run_decay_cycle).to include(success: true, decayed: 1, archived: 0)
        end

        expected = initial_confidence * ((8.0 / 9.0)**Legion::Extensions::Apollo.settings[:power_law_alpha])
        expect(Legion::Data::Model::Apollo::Entry[id: entry_id][:confidence]).to be_within(0.001).of(expected)
      end
    end
  end

  describe '#check_corroboration' do
    let(:host) { runner }

    context 'when Apollo data is not available' do
      before { hide_const('Legion::Data::Model::Apollo') if defined?(Legion::Data::Model::Apollo) }

      it 'returns a structured error' do
        result = host.check_corroboration
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    it 'rejects incorrectly configured scan limits before fetching candidates', :apollo_database do
      expect(Legion::Data::Model::Apollo::Entry).not_to receive(:where)
      [{ candidate_limit: 101 }, { candidate_limit: 0 }, { evidence_limit: 501 }, { evidence_limit: nil }].each do |limits|
        Legion::Settings.with_overlay(extensions: { apollo: { corroboration: limits } }) do
          expect { host.check_corroboration }.to raise_error(ArgumentError, /corroboration/)
        end
      end
    end

    context 'when relation persistence is unavailable', :apollo_database do
      let(:mock_entry_class) { double('Apollo::Entry') }

      before do
        stub_const('Legion::Data::Model::Apollo::Entry', mock_entry_class)
        hide_const('Legion::Data::Model::Apollo::Relation') if defined?(Legion::Data::Model::Apollo::Relation)
      end

      it 'fails before scanning or promoting candidates' do
        expect(mock_entry_class).not_to receive(:where)

        expect(host.check_corroboration).to include(success: false, error: 'apollo_data_not_available')
      end
    end
  end
end
