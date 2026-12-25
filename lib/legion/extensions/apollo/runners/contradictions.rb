# frozen_string_literal: true

require 'legion/data'
require 'legion/llm'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/apollo/helpers/entry_visibility'
require 'legion/extensions/apollo/helpers/embedding'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/pending_contradictions'
require 'legion/extensions/apollo/runners/search'

module Legion
  module Extensions
    module Apollo
      module Runners
        module Contradictions
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Apollo::Helpers::EntryVisibility
          include Legion::Extensions::Apollo::Helpers::Embedding
          include Legion::Extensions::Apollo::Helpers::Similarity
          extend self

          def enqueue(entry_id:, **)
            pending = Legion::Extensions::Apollo::Helpers::PendingContradictions.enqueue(entry_id: entry_id)
            { success: true, queued: true, entry_id: entry_id, pending: pending }
          end

          def scan_pending_contradictions(**)
            items = Legion::Extensions::Apollo::Helpers::PendingContradictions.drain!
            return { success: true, processed: 0, failed: 0 } if items.empty?

            processed = 0
            failed = 0
            items.each_with_index do |entry_id, index|
              contradictions_detect(entry_id: entry_id)
              processed += 1
            rescue NameError, ArgumentError, TypeError, NotImplementedError => e
              handle_exception(e, level: :error, operation: :apollo_contradiction_scan, handled: false)
              items.drop(index).each { |id| Legion::Extensions::Apollo::Helpers::PendingContradictions.enqueue(entry_id: id) }
              raise
            rescue IOError, SystemCallError, RuntimeError, Sequel::Error, Legion::LLM::LLMError, Legion::JSON::ParseError => e
              Legion::Extensions::Apollo::Helpers::PendingContradictions.enqueue(entry_id: entry_id)
              failed += 1
              handle_exception(e, level: :error, operation: 'apollo.contradictions.scan', entry_id: entry_id)
            end
            log.info("Apollo Contradictions.scan_pending_contradictions processed=#{processed} failed=#{failed}")
            { success: failed.zero?, processed: processed, failed: failed }
          end

          private

          def contradictions_detect(entry_id:, **)
            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry) && defined?(Legion::Data::Model::Apollo::Relation)
              raise 'Apollo data is unavailable for contradiction scanning'
            end

            entry = Legion::Data::Model::Apollo::Entry.where(entry_visibility).with_pk(entry_id)
            return { success: true, contradictions: [] } unless entry && entry.status != 'archived'

            provenance = embedding_parse_provenance(value: entry[:embedding_provenance])
            embedding = similarity_parse_vector(vector: entry[:embedding])
            return { success: true, contradictions: [] } unless embedding_valid?(vector: embedding, provenance: provenance, task: :document)
            return { success: true, contradictions: [] } if entry.access_scope != 'global' && !entry.identity_principal_id.to_i.positive?

            search = Legion::Extensions::Apollo::Runners::Search.semantic_search(
              embedding: embedding, provenance: provenance,
              limit: settings[:contradiction][:similar_limit] + 1,
              min_confidence: settings[:contradiction][:min_confidence], statuses: %w[candidate confirmed], domain: entry.knowledge_domain,
              access_scope: entry.access_scope, identity_principal_id: entry.identity_principal_id
            )
            raise IOError, 'Apollo data is unavailable for contradiction scanning' if search[:success] == false

            contradictions = search.fetch(:entries).filter_map do |existing|
              next if existing[:id] == entry_id
              next unless 1.0 - existing[:distance] > settings[:contradiction][:similarity_threshold]
              next unless contradictions_llm_conflict?(content_a: entry.content, content_b: existing[:content])

              existing[:id]
            end
            contradictions_write(entry_id: entry_id, contradictions: contradictions)
            log.info("Apollo Contradictions.detect entry_id=#{entry_id} contradictions=#{contradictions.size}") if contradictions.any?
            { success: true, contradictions: contradictions }
          end

          def contradictions_write(entry_id:, contradictions:, **)
            return if contradictions.empty?

            Legion::Data::Model::Apollo::Entry.db.transaction do
              contradictions.each do |contradicted_id|
                Legion::Data::Model::Apollo::Relation.create(
                  from_entry_id: entry_id, to_entry_id: contradicted_id,
                  relation_type: 'contradicts', source_agent: 'system:contradiction',
                  weight: settings[:contradiction][:relation_weight]
                )
              end
              Legion::Data::Model::Apollo::Entry
                .where(id: [entry_id, *contradictions]).update(status: 'disputed')
            end
          end

          def contradictions_llm_conflict?(content_a:, content_b:, **)
            raise 'LLM is unavailable for contradiction scanning' unless Legion::LLM.started?

            max_chars = settings[:contradiction][:max_content_chars]

            prompt = "A: #{content_a.to_s[0, max_chars]}\n\nB: #{content_b.to_s[0, max_chars]}"
            log.unknown "action=gaia_llm_call source=lex-apollo operation=contradictions_llm_conflict api=structured input_bytes=#{prompt.bytesize}"
            result = Legion::LLM.structured(
              messages: [
                { role: 'system', content: 'Do these two statements contradict each other? Return JSON.' },
                { role: 'user', content: prompt }
              ],
              schema:   { type: 'object', properties: { contradicts: { type: 'boolean' } } },
              caller:   { extension: 'lex-apollo', runner: 'contradictions' }
            )
            contradicts = result.dig(:data, :contradicts)
            raise 'Contradiction classification did not return a boolean' unless [true, false].include?(contradicts)

            contradicts
          end
        end
      end
    end
  end
end
