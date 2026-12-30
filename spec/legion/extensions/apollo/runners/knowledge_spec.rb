# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/helpers/confidence'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/graph_query'
require 'legion/extensions/apollo/helpers/tag_normalizer'
require 'legion/extensions/apollo/helpers/writeback'
require 'legion/extensions/apollo/runners/knowledge'

RSpec.describe Legion::Extensions::Apollo::Runners::Knowledge do
  let(:runner) { described_class }

  before do
    hide_const('Legion::Identity::Process') if defined?(Legion::Identity::Process)
    stub_const('Legion::LLM::Call::Embeddings', Module.new)
    allow(Legion::LLM::Call::Embeddings).to receive(:generate) do |task: :document, **|
      ApolloSpecEmbedding.result(task: task)
    end
  end

  shared_context 'persisted knowledge' do
    let(:database) { Legion::Data::Model::Apollo::Entry.db }
    let(:entry_model) { Legion::Data::Model::Apollo::Entry }

    def persisted_entry(content: 'Ruby is interpreted', **attributes)
      embedding = ApolloSpecEmbedding.result
      entry_model.create(
        { content: content, content_type: 'fact', content_hash: Digest::SHA256.hexdigest(content),
          status: 'confirmed', source_agent: 'worker', tags: Legion::JSON.dump(['ruby']),
          knowledge_domain: 'general', access_scope: 'global', confidence: 0.8,
          embedding: Legion::JSON.dump(embedding[:vector]),
          embedding_provenance: Legion::JSON.dump(embedding[:embedding_provenance]),
          embedding_space_id: embedding[:embedding_provenance][:space_id], embedding_dimensions: 2 }.merge(attributes)
      )
    end
  end

  describe 'retrieval confidence with stale rankings', :apollo_database do
    include_context 'persisted knowledge'

    %i[handle_query retrieve_relevant].each do |operation|
      it "preserves both configured boosts when #{operation} resumes after another retrieval" do
        configured = runner.send(:settings)
        configured = configured.merge(confidence: configured[:confidence].merge(retrieval_boost: 0.07))
        allow(runner).to receive(:settings).and_return(configured)
        ordinary = persisted_entry(confidence: 0.5)
        near_cap = persisted_entry(content: 'Near cap', confidence: 0.97)
        at_cap = persisted_entry(content: 'At cap', confidence: 1.0)
        excluded = persisted_entry(content: 'Other owner', access_scope: 'private', identity_principal_id: 17)
        other = operation == :handle_query ? :retrieve_relevant : :handle_query
        interleaved = false
        first_id = nil
        allow(Legion::Extensions::Apollo::Runners::Search).to receive(:semantic_search).and_wrap_original do |search, **options|
          result = search.call(**options)
          unless interleaved
            interleaved = true
            first_id = result.fetch(:entries).first.fetch(:id)
            expect(runner.public_send(other, query: 'Ruby', requesting_principal_id: 0))
              .to include(success: true, count: 3)
          end
          result
        end

        result = runner.public_send(operation, query: 'Ruby', requesting_principal_id: 0)

        expect(result).to include(success: true, count: 3)
        expect(result.fetch(:entries)).to contain_exactly(
          include(id: ordinary.id, confidence: 0.5),
          include(id: near_cap.id, confidence: 0.97),
          include(id: at_cap.id, confidence: 1.0)
        )
        expect(ordinary.refresh.confidence).to be_within(0.000001).of(0.64)
        expect(near_cap.refresh.confidence).to eq(1.0)
        expect(at_cap.refresh.confidence).to eq(1.0)
        expect([ordinary, near_cap, at_cap].map(&:access_count)).to eq([1, 1, 1])
        expect(excluded.refresh.confidence).to eq(0.8)
        expect(excluded.access_count).to be_zero
        expect(Legion::Data::Model::Apollo::AccessLog.where(action: 'query').select_map(:entry_id)).to eq([first_id])
      end
    end
  end

  describe 'current source continuity', :apollo_database do
    include_context 'persisted knowledge'

    it 'preserves the actual source context across query, retrieval, traversal and export' do
      context = { revision: 'r2', source_entry_ids: [123] }
      entry = persisted_entry(source_agent: 'publisher', source_provider: 'library', source_channel: 'manual',
                              source_context: Legion::JSON.dump(context))
      results = [runner.handle_query(query: 'Ruby'), runner.retrieve_relevant(query: 'Ruby'),
                 runner.handle_traverse(entry_id: entry.id), runner.prepare_mesh_export(target_domain: 'general')]
      expect(results).to all(include(success: true, entries: [include(id: entry.id, source_agent: 'publisher',
                                                                      source_context: context, source_provider: 'library', source_channel: 'manual')]))
    end

    it 'supplies the actual ordinary Legion LLM RAG enrichment from the same current source' do
      require 'legion/llm/inference/steps/rag_context'
      entry = persisted_entry(source_context: Legion::JSON.dump({ revision: 'r2' }))
      persisted_entry(content: 'Obsolete document', is_latest: false)
      consumer = Object.new.extend(Legion::LLM::Inference::Steps::RagContext)
      consumer.instance_variable_set(:@enrichments, {})
      result = consumer.send(:apollo_retrieve_general, query: 'Ruby', limit: 5, confidence: 0.3)
      consumer.send(:record_rag_enrichment, result, :full)
      enrichment = consumer.instance_variable_get(:@enrichments).fetch('rag:context_retrieval')
      expect(enrichment[:data][:entries]).to contain_exactly(include(id: entry.id, source_context: { revision: 'r2' }))
    end

    it 'drops a row withdrawn after semantic selection without boosting or logging it' do
      entry = persisted_entry(confidence: 0.5)
      allow(Legion::Extensions::Apollo::Runners::Search).to receive(:semantic_search).and_wrap_original do |search, **options|
        result = search.call(**options)
        entry.update(is_latest: false)
        result
      end
      expect(runner.handle_query(query: 'Ruby')).to include(success: true, entries: [], count: 0)
      expect(entry.refresh).to have_attributes(confidence: 0.5, access_count: 0)
      expect(Legion::Data::Model::Apollo::AccessLog.count).to eq(0)
    end

    it 'rejects a duplicate withdrawn during embedding refresh' do
      entry = persisted_entry(confidence: 0.5, embedding: nil)
      allow(Legion::Extensions::Apollo::Runners::Embedding).to receive(:generate).and_wrap_original do |generate, **options|
        result = generate.call(**options)
        entry.update(forget_reason: 'withdrawn')
        result
      end
      expect(runner.handle_ingest(content: entry.content, content_hash: entry.content_hash))
        .to include(success: false, error: 'source_unavailable')
      expect(entry.refresh.confidence).to eq(0.5)
    end

    it 'combines duplicate and retrieval boosts without adding another source' do
      entry = persisted_entry(confidence: 0.5)
      allow(Legion::Extensions::Apollo::Runners::Search).to receive(:semantic_search).and_wrap_original do |search, **options|
        result = search.call(**options)
        expect(runner.handle_ingest(content: entry.content, content_hash: entry.content_hash)).to include(success: true, deduped: true)
        result
      end
      expect(runner.handle_query(query: 'Ruby')).to include(success: true, count: 1)
      expect(entry.refresh.confidence).to be_within(0.000001).of(0.54)
      expect(entry_model.count).to eq(1)
      expect(Legion::Data::Model::Apollo::Expertise.count).to eq(0)
    end
  end

  describe 'GAIA state boundaries', :apollo_database do
    include_context 'persisted knowledge'

    it 'keeps staged evidence out of ordinary search, browse, confidence boosts and access logs' do
      pending = runner.handle_ingest(content: 'Provisional observation', is_latest: false)
      expect(pending).to include(success: true, status: 'candidate')
      staged = entry_model[pending.fetch(:entry_id)]
      expect(staged.is_latest).to be(false)
      confidence = staged.confidence
      current = persisted_entry(content: 'Verified observation')
      persisted_entry(content: 'Expired observation', expires_at: Time.now - 60, created_at: Time.now + 1)

      expect(runner.query_knowledge(query: 'observation', limit: 1)[:entries]).to contain_exactly(include(id: current.id))
      expect(runner.query_knowledge(query: '')[:entries]).to contain_exactly(include(id: current.id))
      expect(runner.retrieve_relevant(query: 'observation')[:entries]).to contain_exactly(include(id: current.id))
      expect(staged.refresh.confidence).to eq(confidence)
      expect(staged.access_count).to be_zero
      expect(Legion::Data::Model::Apollo::AccessLog.where(action: 'query').select_map(:entry_id)).to eq([current.id])
      expect(entry_model.count).to eq(3)
    end

    it 'narrows an in-process retrieval to the requested visible IDs before ranking' do
      unrelated = persisted_entry(content: 'Other document')
      foreign = persisted_entry(content: 'Other private document', access_scope: 'private', identity_principal_id: 17)
      selected = persisted_entry(content: 'Selected document', access_scope: 'private', identity_principal_id: 18)
      args = { query: 'document', limit: 1, requesting_principal_id: 18 }

      expect(runner.retrieve_relevant(**args, entry_ids: [foreign.id, selected.id])[:entries]).to contain_exactly(include(id: selected.id))
      expect(runner.retrieve_relevant(**args, entry_ids: [])[:entries]).to be_empty
      expect(unrelated.refresh.confidence).to eq(0.8)
      expect(foreign.refresh.confidence).to eq(0.8)
    end

    it 'keeps graph visibility and storage helpers available on hosted and direct readers' do
      persisted_entry(content: 'protected', tags: Legion::JSON.dump(%w[gaia response-attribution]))
      visible = persisted_entry(content: 'visible')
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)

      [runner, Legion::Extensions::Apollo::Client.new].each do |receiver|
        expect(receiver.handle_query(query: '')[:entries]).to contain_exactly(include(id: visible.id))
        expect(receiver).not_to respond_to(:entry_restricted?)
      end
    end

    it 'stops tagged writes and lookups before invoking any embedding provider' do
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      [%w[gaia response-attribution], %w[bond calibration], %w[partner preference], %w[self-knowledge behavior],
       %w[theory_of_mind agent_model], %w[gaia_lifecycle], %w[gaia_calibration], %w[partner:person],
       %w[owner:person], %w[partner_interaction], %w[one two three four five six gaia_private]].each do |tags|
        expect(runner.handle_ingest(content: 'synthetic tracker', tags: tags))
          .to include(success: false, error: 'private_gaia_state')
        expect(runner.retrieve_relevant(query: 'synthetic tracker', tags: tags))
          .to include(success: false, error: 'private_gaia_state')
      end
      expect(runner.handle_ingest(content: 'synthetic tracker', metadata: { 'gaia_private' => true }))
        .to include(success: false, error: 'private_gaia_state')
      expect(runner.handle_ingest(content: 'synthetic tracker', context: { 'tags' => %w[self-knowledge bond] }))
        .to include(success: false, error: 'private_gaia_state')
      expect(runner.handle_traverse(entry_id: 1, context: { gaia_private: true }))
        .to include(success: false, error: 'private_gaia_state')
      expect(runner.related_entries(entry_id: 1, metadata: { incognito: true }))
        .to include(success: false, error: 'private_gaia_state')
      expect(entry_model.count).to eq(0)
    end

    it 'blocks nested reference evidence before normalization or embedding' do
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      evidence = { available: true, matches: [{ gaia_private: true, excerpt: 'synthetic excerpt' }] }
      expect(runner.handle_ingest(content: evidence)).to include(success: false, error: 'private_gaia_state')
      expect(runner.store_knowledge(content: 'fixture', content_type: :fact, context: evidence))
        .to include(success: false, error: 'private_gaia_state')
      expect(runner.retrieve_relevant(query: [evidence])).to include(success: false, error: 'private_gaia_state')
      expect(runner.query_knowledge(query: 'fixture', context: { evidence: evidence }))
        .to include(success: false, error: 'private_gaia_state')
      expect(entry_model.count).to eq(0)
    end

    it 'excludes a stored private context even when the legacy record has no reserved tags' do
      hidden = persisted_entry(content: 'hidden', source_context: Legion::JSON.dump({ nested: [{ gaia_private: true }] }))
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      expect(runner.handle_query(query: '')).to include(success: true, entries: [])
      expect(runner.prepare_mesh_export(target_domain: 'general')).to include(success: true, entries: [])
      expect(runner.handle_ingest(content: 'duplicate', content_hash: hidden.content_hash))
        .to include(success: false, error: 'private_gaia_state')
      expect(hidden.refresh.confidence).to eq(0.8)
    end

    it 'does not browse, export, refresh or re-embed legacy GAIA rows' do
      hidden = persisted_entry(content: 'legacy', tags: '["self-knowledge","bond"]', embedding: nil,
                               embedding_space_id: nil, embedding_provenance: nil)
      visible = persisted_entry(content: 'visible')
      expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
      expect(runner.handle_query(query: '')[:entries]).to contain_exactly(include(id: visible.id))
      expect(runner.prepare_mesh_export(target_domain: 'general')[:entries]).to contain_exactly(include(id: visible.id))
      expect(runner.handle_ingest(content: 'duplicate', content_hash: hidden.content_hash))
        .to include(success: false, error: 'private_gaia_state')
      expect(Legion::Extensions::Apollo::Runners::Maintenance.reembed_entries)
        .to include(success: true, scanned: 0, updated: 0)
      expect(hidden.refresh.confidence).to eq(0.8)
    end
  end

  describe '#store_knowledge' do
    it 'returns a message payload hash' do
      result = runner.store_knowledge(
        content:      'Vault namespace ash1234 uses PKI',
        content_type: :fact,
        tags:         %w[vault pki]
      )
      expect(result).to be_a(Hash)
      expect(result[:action]).to eq(:store)
      expect(result[:content]).to eq('Vault namespace ash1234 uses PKI')
      expect(result[:content_type]).to eq(:fact)
      expect(result[:tags]).to eq(%w[vault pki])
    end

    it 'includes source_agent when provided' do
      result = runner.store_knowledge(
        content: 'test', content_type: :fact, source_agent: 'worker-1'
      )
      expect(result[:source_agent]).to eq('worker-1')
    end

    it 'falls back to :observation for unrecognized content_type' do
      result = runner.store_knowledge(content: 'test', content_type: 'invalid_type')
      expect(result[:content_type]).to eq(:observation)
    end

    it 'normalizes LLM-provided content_type "reasoning" to :concept' do
      result = runner.store_knowledge(content: 'test', content_type: 'reasoning')
      expect(result[:content_type]).to eq(:concept)
    end

    it 'normalizes "text" to :observation' do
      result = runner.store_knowledge(content: 'test', content_type: 'text')
      expect(result[:content_type]).to eq(:observation)
    end

    it 'normalizes "text/plain" to :observation' do
      result = runner.store_knowledge(content: 'test', content_type: 'text/plain')
      expect(result[:content_type]).to eq(:observation)
    end

    it 'strips leading colon from ":fact"' do
      result = runner.store_knowledge(content: 'test', content_type: ':fact')
      expect(result[:content_type]).to eq(:fact)
    end

    it 'normalizes "inference" to :association' do
      result = runner.store_knowledge(content: 'test', content_type: 'inference')
      expect(result[:content_type]).to eq(:association)
    end

    it 'accepts all valid CONTENT_TYPES unchanged' do
      %i[fact concept procedure association observation].each do |ct|
        result = runner.store_knowledge(content: 'test', content_type: ct)
        expect(result[:content_type]).to eq(ct)
      end
    end
  end

  describe '#query_knowledge' do
    it 'returns a query payload hash' do
      result = runner.query_knowledge(query: 'PKI configuration')
      expect(result[:action]).to eq(:query)
      expect(result[:query]).to eq('PKI configuration')
    end

    it 'accepts custom limit and filters' do
      result = runner.query_knowledge(
        query: 'vault', limit: 5, min_confidence: 0.5,
        status: [:confirmed], tags: %w[vault]
      )
      expect(result[:limit]).to eq(5)
      expect(result[:min_confidence]).to eq(0.5)
      expect(result[:status]).to eq([:confirmed])
      expect(result[:tags]).to eq(%w[vault])
    end
  end

  describe '#related_entries' do
    it 'returns a traversal payload hash' do
      result = runner.related_entries(entry_id: 'uuid-123')
      expect(result[:action]).to eq(:traverse)
      expect(result[:entry_id]).to eq('uuid-123')
    end

    it 'accepts relation_types filter' do
      result = runner.related_entries(
        entry_id: 'uuid-123', relation_types: %w[causes depends_on], depth: 3
      )
      expect(result[:relation_types]).to eq(%w[causes depends_on])
      expect(result[:depth]).to eq(3)
    end
  end

  describe '#deprecate_entry' do
    it 'retains the client action envelope without claiming a completed service mutation' do
      result = runner.deprecate_entry(entry_id: 'uuid-123', reason: 'outdated')
      expect(result[:action]).to eq(:deprecate)
      expect(result).not_to have_key(:success)
    end
  end

  describe '#handle_ingest' do
    let(:host) { runner }

    context 'when Apollo data is not available' do
      it 'rejects private ingestion and reports missing data for public calls on both receivers' do
        expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)
        [runner, Legion::Extensions::Apollo::Client.new].each do |receiver|
          expect(receiver.handle_ingest(content: 'fixture', tags: %w[bond attachment]))
            .to eq(success: false, error: 'private_gaia_state')
          expect(receiver.handle_ingest(content: 'fixture')).to eq(success: false, error: 'apollo_data_not_available')
          expect(receiver.handle_query(query: 'fixture')).to eq(success: false, error: 'apollo_data_not_available')
        end
      end

      it 'returns a structured error' do
        result = host.handle_ingest(content: 'test', content_type: 'fact')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when Apollo data is available', :apollo_database do
      include_context 'persisted knowledge'

      it 'limits stored tags after inspecting the complete incoming list for private data' do
        Legion::Settings.with_overlay(extensions: { apollo: { ingest: { max_tags: 1 } } }) do
          hidden = host.handle_ingest(content: 'private fixture', tags: %w[ordinary gaia_private])
          expect(hidden).to include(success: false, error: 'private_gaia_state')
          result = host.handle_ingest(content: 'valid fixture', tags: %w[ordinary secondary])
          expect(Legion::JSON.load(entry_model[result[:entry_id]].tags)).to eq(['ordinary'])
        end
      end

      it 'persists a novel candidate that can be retrieved in the generated embedding space' do
        result = host.handle_ingest(content: 'Ruby is great', content_type: 'fact',
                                    tags: ['Ruby'], source_agent: 'agent-1')

        expect(result).to include(success: true, status: 'candidate', corroborated: false)
        retrieved = host.retrieve_relevant(query: 'Ruby', min_confidence: 0.0)
        expect(retrieved).to include(success: true, entries: [include(id: result[:entry_id], content: 'Ruby is great', tags: ['ruby'])])
        expect(Legion::Data::Model::Apollo::AccessLog.all.map(&:values)).to contain_exactly(
          include(entry_id: result[:entry_id], agent_id: 'agent-1', action: 'ingest')
        )
      end

      it 'sanitizes null bytes and invalid UTF-8 before content becomes queryable' do
        content = "hello\x00\xC3(world".dup.force_encoding(Encoding::UTF_8)
        result = host.handle_ingest(content: content, content_type: 'fact')

        expect(result[:success]).to be true
        expect(host.handle_query(query: '', min_confidence: 0.0)[:entries]).to contain_exactly(include(content: 'hello(world'))
      end

      context 'content hash dedup' do
        let!(:existing_entry) { persisted_entry(content: 'test', content_hash: 'same-hash') }

        it 'reuses a provenanced active entry without requiring an embedding provider' do
          expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)

          result = host.handle_ingest(content: 'test', content_hash: 'same-hash')

          expect(result).to include(success: true, deduped: true, entry_id: existing_entry.id)
          expect(entry_model.count).to eq(1)
          expect(existing_entry.refresh.confidence).to be > 0.8
        end

        it 'regenerates legacy embeddings before reporting a duplicate as reusable' do
          existing_entry.update(embedding_provenance: nil, embedding_space_id: nil, embedding_dimensions: nil)

          result = host.handle_ingest(content: 'test', content_hash: 'same-hash')

          expect(result).to include(success: true, deduped: true, entry_id: existing_entry.id)
          expect(host.retrieve_relevant(query: 'test')[:entries]).to contain_exactly(include(id: existing_entry.id))
          expect(entry_model.count).to eq(1)
        end

        it 'does not report dedup success or boost confidence when legacy regeneration fails' do
          existing_entry.update(embedding_provenance: nil, embedding_space_id: nil)
          allow(Legion::LLM::Call::Embeddings).to receive(:generate).and_raise(Legion::LLM::LLMError, 'provider unavailable')

          result = host.handle_ingest(content: 'test', content_hash: 'same-hash')

          expect(result).to include(success: false, error: include('provider unavailable'))
          expect(existing_entry.refresh.confidence).to eq(0.8)
          expect(existing_entry.embedding_provenance).to be_nil
        end

        it 'does not reuse another principal or scope with the same hash' do
          existing_entry.update(access_scope: 'private', identity_principal_id: 7)

          result = host.handle_ingest(content: 'test', content_hash: 'same-hash',
                                      access_scope: 'private', identity_principal_id: 8)

          expect(result).to include(success: true, corroborated: false)
          expect(result[:entry_id]).not_to eq(existing_entry.id)
          expect(host.retrieve_relevant(query: 'test', min_confidence: 0.0,
                                        requesting_principal_id: 8)[:entries]).to contain_exactly(include(id: result[:entry_id]))
        end

        it 'does not deduplicate against an archived entry' do
          existing_entry.update(status: 'archived')
          result = host.handle_ingest(content: 'test', content_hash: 'same-hash')

          expect(result).to include(success: true, status: 'candidate')
          expect(result[:entry_id]).not_to eq(existing_entry.id)
        end

        it 'returns the concurrent winner after an insert uniqueness conflict' do
          winner_values = existing_entry.values.except(:id)
          existing_entry.destroy
          winner_id = nil
          allow(entry_model).to receive(:create).and_raise(Sequel::UniqueConstraintViolation, 'duplicate hash')
          # Make the competing row visible after the pre-check but before the insert savepoint.
          allow(database).to receive(:transaction).and_wrap_original do |original, **options, &block|
            winner_id = Legion::Data::Model::Apollo::Entry.insert(winner_values) if options[:savepoint]
            original.call(**options, &block)
          end

          result = host.handle_ingest(content: 'test', content_hash: 'same-hash')

          expect(result).to include(success: true, entry_id: winner_id)
        end

        it 'returns failure when a uniqueness conflict has no visible winner' do
          existing_entry.destroy
          allow(entry_model).to receive(:create).and_raise(Sequel::UniqueConstraintViolation, 'duplicate hash')

          expect(host.handle_ingest(content: 'test', content_hash: 'same-hash')).to include(
            success: false, error: 'duplicate hash'
          )
          expect(entry_model.count).to eq(0)
        end
      end

      it 'rejects private writes without an explicit usable owner' do
        result = host.handle_ingest(content: 'private fact', access_scope: 'private', identity_principal_id: nil)

        expect(result).to include(success: false, error: 'identity_required')
        expect(entry_model.count).to eq(0)
      end
    end

    context 'when Sequel raises an error', :apollo_database do
      before do
        allow(Legion::Data::Model::Apollo::Entry).to receive(:where)
          .and_raise(Sequel::Error, 'connection lost')
      end

      it 'returns a structured error' do
        allow(host).to receive(:handle_exception)

        result = host.handle_ingest(content: 'test', content_type: 'fact', source_agent: 'a')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('connection lost')
      end
    end

    context 'invalid content' do
      it 'returns an actionable failure for missing content' do
        expect(host.handle_ingest(content: nil)).to include(success: false, error: 'content is required')
      end

      it 'does not allow newline-bearing tags to forge warning log lines' do
        logger = double('logger', debug: nil, warn: nil)
        allow(host).to receive(:log).and_return(logger)

        host.handle_ingest(content: nil, tags: ["evil\nFAKE LOG LINE", 'normal'])

        expect(logger).to have_received(:warn) do |message|
          expect(message).to include('evil FAKE LOG LINE')
          expect(message).not_to include("\n")
        end
      end
    end

    context 'contradiction detection', :apollo_database do
      include_context 'persisted knowledge'

      it 'returns accepted ingestion without synchronous contradiction results when disabled' do
        expect(host.handle_ingest(content: 'test fact')).to include(success: true, contradictions: [])
      end

      it 'makes enabled ingestion available to the asynchronous contradiction scan' do
        scanner = Legion::Extensions::Apollo::Runners::Contradictions
        result = Legion::Settings.with_overlay(extensions: { apollo: { contradiction: { enabled: true } } }) do
          host.handle_ingest(content: 'enabled test')
        end

        expect(result).to include(success: true, contradictions: [])
        expect(entry_model[result[:entry_id]].content).to eq('enabled test')
        expect(scanner.scan_pending_contradictions).to include(success: true, processed: 1, failed: 0)
        expect(scanner.scan_pending_contradictions).to include(success: true, processed: 0)
      end
    end
  end

  describe '#handle_query' do
    let(:host) { runner }

    context 'when Apollo data is not available' do
      it 'returns a structured error' do
        result = host.handle_query(query: 'test')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when semantic query access logging is unavailable', :apollo_database do
      let(:mock_entry_class) { double('Apollo::Entry') }

      before do
        stub_const('Legion::Data::Model::Apollo::Entry', mock_entry_class)
        hide_const('Legion::Data::Model::Apollo::AccessLog') if defined?(Legion::Data::Model::Apollo::AccessLog)
      end

      it 'fails before embedding, lookup, or confidence mutation' do
        expect(mock_entry_class).not_to receive(:db)
        expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)

        expect(host.handle_query(query: 'semantic query')).to include(
          success: false, error: 'apollo_data_not_available'
        )
      end
    end

    context 'when Apollo data is available', :apollo_database do
      include_context 'persisted knowledge'

      before { persisted_entry }

      it 'returns matching entries' do
        result = host.handle_query(query: 'Ruby', agent_id: 'agent-2')
        expect(result[:success]).to be true
        expect(result[:count]).to eq(1)
        expect(result[:entries].first[:content]).to eq('Ruby is interpreted')
      end
    end

    context 'when no results found', :apollo_database do
      include_context 'persisted knowledge'

      it 'returns empty entries array' do
        result = host.handle_query(query: 'nonexistent')
        expect(result[:success]).to be true
        expect(result[:entries]).to eq([])
        expect(result[:count]).to eq(0)
      end
    end

    context 'when query is browse-shaped', :apollo_database do
      include_context 'persisted knowledge'

      let!(:candidate) { persisted_entry(content: 'Candidate fact', status: 'candidate') }
      let!(:confirmed) { persisted_entry(content: 'Confirmed fact', tags: '["clinical"]', knowledge_domain: 'clinical') }

      it 'uses the configured semantic threshold while keeping an empty query in browse mode' do
        Legion::Settings.with_overlay(extensions: { apollo: { query: { min_semantic_chars: 5 } } }) do
          expect(host.handle_query(query: 'ruby')).to include(mode: :browse, count: 2)
        end
        Legion::Settings.with_overlay(extensions: { apollo: { query: { min_semantic_chars: 0 } } }) do
          expect(host.handle_query(query: 'x')[:entries]).to contain_exactly(include(id: confirmed.id))
          expect(host.handle_query(query: '')).to include(mode: :browse, count: 2)
        end
      end

      it 'keeps semantic and retrieval defaults distinct and honors explicit status and match filters' do
        original = Legion::Settings[:extensions][:apollo][:query]
        Legion::Settings[:extensions][:apollo][:query] = original.merge(semantic_statuses: ['candidate'], retrieval_statuses: ['confirmed'], tag_match: 'all')
        expect(host.handle_query(query: 'ruby')[:entries]).to contain_exactly(include(id: candidate.id))
        expect(host.retrieve_relevant(query: 'ruby')[:entries]).to contain_exactly(include(id: confirmed.id))
        expect(host.query_knowledge(query: 'ruby')[:entries]).to contain_exactly(include(id: confirmed.id))
        expect(host.handle_query(query: 'ruby', status: [:confirmed])[:entries]).to contain_exactly(include(id: confirmed.id))
        expect(host.handle_query(query: '', tags: %w[ruby clinical])[:entries]).to be_empty
        expect(host.handle_query(query: '', tags: %w[ruby clinical], tag_match: 'any')[:count]).to eq(2)
      ensure
        Legion::Settings[:extensions][:apollo][:query] = original
      end

      it 'includes candidates without generating an embedding' do
        expect(Legion::LLM::Call::Embeddings).not_to receive(:generate)

        result = host.handle_query(query: 'x')

        expect(result).to include(success: true, mode: :browse)
        expect(result[:entries].map { |entry| entry[:id] }).to contain_exactly(candidate.id, confirmed.id)
      end

      it 'honors an explicit confirmed status filter' do
        result = host.handle_query(query: 'x', status: [:confirmed])

        expect(result[:entries]).to contain_exactly(include(id: confirmed.id))
      end

      it 'intersects tags and domain filters' do
        expect(host.handle_query(query: 'x', tags: ['clinical'], domain: 'clinical')[:entries])
          .to contain_exactly(include(id: confirmed.id))
        expect(host.handle_query(query: 'x', tags: ['ruby'], domain: 'clinical')[:entries]).to eq([])
      end

      it 'does not disguise provider failure as browse results' do
        allow(Legion::LLM::Call::Embeddings).to receive(:generate).and_raise(Legion::LLM::LLMError, 'provider unavailable')

        expect(host.handle_query(query: 'clinical evidence')).to include(success: false, error: 'provider unavailable')
        expect(candidate.refresh.confidence).to eq(0.8)
        expect(confirmed.refresh.confidence).to eq(0.8)
        expect(Legion::Data::Model::Apollo::AccessLog.count).to eq(0)
      end

      it 'propagates programming errors instead of presenting empty search results' do
        allow(Legion::LLM::Call::Embeddings).to receive(:generate).and_raise(NoMethodError, 'provider bug')

        expect { host.handle_query(query: 'clinical evidence') }.to raise_error(NoMethodError, 'provider bug')
      end
    end
  end

  describe '#retrieve_relevant' do
    let(:host) { runner }

    it 'returns skipped when skip is true' do
      result = host.retrieve_relevant(skip: true)
      expect(result[:status]).to eq(:skipped)
    end

    context 'when Apollo data is not available' do
      it 'returns a structured error' do
        result = host.retrieve_relevant(query: 'test')
        expect(result[:success]).to be false
      end
    end

    context 'with a canonical database', :apollo_database do
      include_context 'persisted knowledge'

      it 'returns empty when query is nil' do
        result = host.retrieve_relevant(query: nil)

        expect(result[:success]).to be true
        expect(result[:entries]).to eq([])
      end

      it 'returns empty when query is blank' do
        result = host.retrieve_relevant(query: '  ')

        expect(result[:success]).to be true
        expect(result[:entries]).to eq([])
      end
    end

    context 'with valid query and data available', :apollo_database do
      include_context 'persisted knowledge'

      let!(:entry) { persisted_entry }

      it 'returns entries without access logging' do
        result = host.retrieve_relevant(query: 'Ruby facts')
        expect(result[:success]).to be true
        expect(result[:count]).to eq(1)
        expect(result[:entries]).to contain_exactly(include(id: entry.id, content: entry.content))
        expect(Legion::Data::Model::Apollo::AccessLog.count).to eq(0)
        expect(entry.refresh.confidence).to be > 0.8
      end
    end
  end

  describe '#handle_traverse' do
    let(:host) { runner }

    context 'when Apollo data is not available' do
      it 'returns a structured error' do
        result = host.handle_traverse(entry_id: 'uuid-123')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when Apollo data is available', :apollo_database do
      before do
        Legion::Data::Model::Apollo::Entry.insert(id: 1, content: 'root', content_type: 'fact', status: 'confirmed',
                                                  confidence: 0.8, tags: '["ruby"]', source_agent: 'agent-1')
        Legion::Data::Model::Apollo::Entry.insert(id: 2, content: 'related', content_type: 'concept', status: 'confirmed',
                                                  confidence: 0.6, tags: '["ruby"]', source_agent: 'agent-2')
        Legion::Data::Model::Apollo::Relation.insert(from_entry_id: 1, to_entry_id: 2, relation_type: 'depends_on', weight: 0.8)
      end

      it 'executes traversal SQL and returns formatted entries' do
        result = host.handle_traverse(entry_id: 1, agent_id: 'agent-x')
        expect(result[:success]).to be true
        expect(result[:count]).to eq(2)
        expect(result[:entries].first[:depth]).to eq(0)
        expect(result[:entries].last[:activation]).to eq(0.48)
        expect(Legion::Data::Model::Apollo::AccessLog.first.values).to include(entry_id: 1, agent_id: 'agent-x', action: 'query')
      end
    end

    context 'when Sequel raises an error', :apollo_database do
      before do
        allow(Legion::Data::Model::Apollo::Entry).to receive(:select)
          .and_raise(Sequel::Error, 'connection lost')
      end

      it 'returns a structured error' do
        result = host.handle_traverse(entry_id: 'uuid-1')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('connection lost')
      end
    end
  end

  describe '#redistribute_knowledge' do
    let(:host) { runner }

    context 'when Apollo data is not available' do
      it 'returns a structured error' do
        result = host.redistribute_knowledge(agent_id: 'agent-x')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when the departing agent has no confirmed entries', :apollo_database do
      include_context 'persisted knowledge'

      it 'returns success with zero redistributed' do
        result = host.redistribute_knowledge(agent_id: 'departed-1')
        expect(result[:success]).to be true
        expect(result[:redistributed]).to eq(0)
      end
    end

    context 'when the departing agent has confirmed entries', :apollo_database do
      include_context 'persisted knowledge'

      let(:stored_traces) { [] }

      before do
        persisted_entry(source_agent: 'departed-2')
        store = double('trace store')
        allow(store).to receive(:store) { |trace| stored_traces << trace }
        stub_const('Legion::Extensions::Agentic::Memory::Trace', Module.new)
        allow(Legion::Extensions::Agentic::Memory::Trace).to receive(:shared_store).and_return(store)
        stub_const('Legion::Extensions::Agentic::Memory::Trace::Helpers::Trace', Module.new)
        allow(Legion::Extensions::Agentic::Memory::Trace::Helpers::Trace).to receive(:new_trace) { |**attributes| attributes }
      end

      it 'returns the count of redistributed entries' do
        persisted_entry(content: 'legacy', source_agent: 'departed-2', tags: '["partner_interaction"]')
        persisted_entry(content: 'private', source_agent: 'departed-2', access_scope: 'private', identity_principal_id: 7)
        result = host.redistribute_knowledge(agent_id: 'departed-2')
        expect(result[:success]).to be true
        expect(result[:redistributed]).to eq(1)
        expect(result[:agent_id]).to eq('departed-2')
        expect(stored_traces).to contain_exactly(include(content_payload: include(content: 'Ruby is interpreted', source_agent: 'departed-2')))
      end

      it 'does not report redistribution when the memory sink is unavailable' do
        allow(Legion::Extensions::Agentic::Memory::Trace).to receive(:shared_store).and_return(nil)

        expect(host.redistribute_knowledge(agent_id: 'departed-2')).to include(
          success: false, error: 'memory_trace_not_available', redistributed: 0
        )
      end
    end

    context 'when Sequel raises an error', :apollo_database do
      before do
        allow(Legion::Data::Model::Apollo::Entry).to receive(:where)
          .and_raise(Sequel::Error, 'db error')
      end

      it 'returns a structured error' do
        result = host.redistribute_knowledge(agent_id: 'agent-x')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('db error')
      end
    end
  end

  describe '#prepare_mesh_export' do
    let(:host) { runner }

    context 'when Legion::Data is not available' do
      it 'returns a structured error' do
        result = host.prepare_mesh_export(target_domain: 'clinical_care')
        expect(result[:success]).to be false
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when data is available', :apollo_database do
      include_context 'persisted knowledge'

      let!(:clinical_entry) { persisted_entry(content: 'treatment', knowledge_domain: 'clinical_care') }
      let!(:claims_entry) { persisted_entry(content: 'denial', knowledge_domain: 'claims_optimization') }

      before do
        persisted_entry(content: 'private treatment', knowledge_domain: 'clinical_care',
                        access_scope: 'private', identity_principal_id: 7)
      end

      it 'filters entries by domain compatibility and excludes private knowledge' do
        result = host.prepare_mesh_export(target_domain: 'clinical_care')

        expect(result).to include(success: true, target_domain: 'clinical_care')
        expect(result[:entries]).to contain_exactly(include(id: clinical_entry.id))
      end

      it 'applies the configured domain rule for a string target before limiting export' do
        Legion::Settings.with_overlay(extensions: { apollo: { domain_isolation: { partner: ['claims_optimization'] } } }) do
          result = host.prepare_mesh_export(target_domain: 'partner', limit: 1)
          expect(result[:entries]).to contain_exactly(include(id: claims_entry.id))
        end
      end

      it 'allows all public domains when target is general' do
        result = host.prepare_mesh_export(target_domain: 'general')

        expect(result[:entries].map { |entry| entry[:id] }).to contain_exactly(clinical_entry.id, claims_entry.id)
      end

      it 'restricts claims_optimization to only claims entries' do
        result = host.prepare_mesh_export(target_domain: 'claims_optimization')

        expect(result[:entries]).to contain_exactly(include(id: claims_entry.id))
      end
    end
  end

  describe '#handle_erasure_request' do
    let(:host) { runner }

    context 'when Legion::Data is not available' do
      it 'returns zero counts with error' do
        result = host.handle_erasure_request(agent_id: 'agent-dead')
        expect(result[:deleted]).to eq(0)
        expect(result[:redacted]).to eq(0)
        expect(result[:error]).to eq('apollo_data_not_available')
      end
    end

    context 'when data is available', :apollo_database do
      include_context 'persisted knowledge'

      it 'rolls back removal if redaction fails' do
        candidate = persisted_entry(content: 'retryable', status: 'candidate', source_agent: 'retired')
        allow(Legion::Data::Model::Apollo::Entry).to receive(:where).and_call_original
        allow(Legion::Data::Model::Apollo::Entry).to receive(:where).with(source_agent: 'retired', status: 'confirmed')
                                                                    .and_raise(Sequel::Error, 'redaction failed')

        expect(host.handle_erasure_request(agent_id: 'retired')).to include(deleted: 0, redacted: 0, error: 'redaction failed')
        expect(candidate.refresh.source_agent).to eq('retired')
      end

      it 'deletes unconfirmed knowledge and redacts identity without erasing corroborated content or other agents' do
        candidate = persisted_entry(content: 'unconfirmed', status: 'candidate', source_agent: 'agent-dead')
        confirmed = persisted_entry(content: 'corroborated', source_agent: 'agent-dead',
                                    identity_principal_id: 7, identity_id: 9, identity_canonical_name: 'private-name')
        other = persisted_entry(content: 'other agent', source_agent: 'agent-alive')

        result = host.handle_erasure_request(agent_id: 'agent-dead')

        expect(result).to include(deleted: 1, redacted: 1, agent_id: 'agent-dead')
        expect(entry_model[candidate.id]).to be_nil
        expect(confirmed.refresh.values).to include(content: 'corroborated', source_agent: 'redacted',
                                                    identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil)
        expect(other.refresh.source_agent).to eq('agent-alive')
      end
    end

    context 'when Sequel raises an error', :apollo_database do
      before do
        allow(Legion::Data::Model::Apollo::Entry).to receive(:where).and_raise(Sequel::Error, 'db gone')
      end

      it 'returns zero counts with the error message' do
        result = host.handle_erasure_request(agent_id: 'agent-dead')
        expect(result[:deleted]).to eq(0)
        expect(result[:redacted]).to eq(0)
        expect(result[:error]).to eq('db gone')
      end
    end
  end
end
