# frozen_string_literal: true

require 'legion/data'
require 'legion/settings/helper'
require 'legion/logging/helper'
require 'legion/extensions/apollo/helpers/embedding'
require 'legion/extensions/apollo/helpers/entry_visibility'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/storage'

module Legion
  module Extensions
    module Apollo
      module Runners
        module Search
          include Legion::Settings::Helper
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Extensions::Apollo::Helpers::Embedding
          include Legion::Extensions::Apollo::Helpers::EntryVisibility
          include Legion::Extensions::Apollo::Helpers::Similarity
          include Legion::Extensions::Apollo::Helpers::Storage
          extend self

          RESULT_COLUMNS = %i[id content content_type confidence tags source_agent access_count created_at knowledge_domain
                              access_scope identity_principal_id source_provider source_channel source_context content_hash].freeze

          # Internal vector comparisons can include service-only ownership fields.
          # The public search inputs and response formatting belong to Knowledge.
          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

            definition :semantic_search,
                       desc: 'Compare routed Apollo embeddings inside the service.',
                       remote_invocable: false, mcp_exposed: false
          end

          def semantic_search(embedding:, provenance:, limit: settings[:query][:default_limit], **filters)
            provenance = embedding_parse_provenance(value: provenance)
            unless embedding_valid?(vector: embedding, provenance: provenance)
              raise ArgumentError, 'Apollo semantic search requires a valid embedding and provenance'
            end
            raise ArgumentError, 'Apollo search limit must be a positive integer' unless limit.is_a?(Integer) && limit.positive?

            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return { success: false, error: 'apollo_data_not_available', entries: [], count: 0 }
            end

            matches = Legion::Data::Model::Apollo::Entry.select(*RESULT_COLUMNS, :embedding)
                                                        .where(embedding_space_id: provenance[:space_id], embedding_dimensions: provenance[:dimensions])
                                                        .exclude(embedding: nil).where(&current_entry).where(search_filters(**filters))
            entries = case Legion::Data::Model::Apollo::Entry.db.database_type
                      when :postgres
                        search_postgres_top_matches(matches: matches, embedding: embedding, provenance: provenance, limit: limit)
                      when :sqlite
                        search_sqlite_top_matches(candidates: matches.select_append(:embedding_provenance),
                                                  embedding: embedding, provenance: provenance, limit: limit)
                      else raise ArgumentError, 'unsupported Apollo adapter'
                      end
            { success: true, entries: entries, count: entries.size }
          end

          private

          def search_filters(min_confidence: settings[:query][:default_min_confidence], statuses: settings[:query][:retrieval_statuses],
                             tag_match: settings[:query][:tag_match], **filters)
            conditions = [
              entry_visibility(requesting_principal_id: filters[:requesting_principal_id]),
              Sequel[:confidence] >= min_confidence
            ]
            conditions << { status: Array(statuses).map(&:to_s) } unless Array(statuses).empty?
            if filters.key?(:entry_ids)
              ids = filters[:entry_ids]
              unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) || id.is_a?(String) }
                raise ArgumentError, 'Apollo entry IDs must be an array of integers or strings'
              end

              conditions << { id: ids }
            end
            conditions << { knowledge_domain: filters[:domain] } if filters[:domain]
            conditions << storage_tag_filter(tags: filters[:tags], tag_match: tag_match) unless Array(filters[:tags]).empty?
            conditions << Sequel.|({ source_agent: nil }, Sequel.~(source_agent: filters[:exclude_source_agents])) if filters[:exclude_source_agents]&.any?
            if filters[:access_scope]
              scope = filters[:access_scope].to_s
              conditions << { access_scope: scope }
              conditions << { identity_principal_id: filters[:identity_principal_id] } unless scope == 'global'
            end
            Sequel.&(*conditions)
          end

          def search_postgres_top_matches(matches:, embedding:, provenance:, limit:, **)
            # Materialize the compatible space before pgvector evaluates distance.
            comparison = provenance.except(:task)
            projection = "embedding_provenance - 'task'"
            if provenance[:identity_source] == 'revision'
              comparison = comparison.except(:instance)
              projection += " - 'instance'"
            end
            compatible = matches.where(Sequel.lit('vector_dims(embedding) = ?', provenance[:dimensions]))
                                .where(Sequel.lit("(#{projection}) = CAST(? AS jsonb)", Sequel.pg_jsonb(comparison)))
                                .where(Sequel.lit("embedding_provenance->>'task' = 'document'"))
                                .where(Sequel.lit("jsonb_typeof(embedding_provenance->'instance') = 'string'"))
                                .where(Sequel.lit("length(trim(embedding_provenance->>'instance')) > 0"))
                                .where(Sequel.lit('vector_norm(embedding) > 0'))
            vector = storage_serialize_embedding(vector: embedding)
            distance = Sequel.lit('embedding <=> CAST(? AS vector)', vector)
            Legion::Data::Model::Apollo::Entry.with(:compatible, compatible, materialized: true).from(:compatible)
                                              .select(*RESULT_COLUMNS, distance.as(:distance)).order(:distance, :id).limit(limit).all.map do |entry|
              entry.values.merge(tags: storage_deserialize_tags(tags: entry[:tags]))
            end
          end

          def search_sqlite_top_matches(candidates:, embedding:, provenance:, limit:)
            matches = []
            candidates.each do |entry|
              row = entry.values
              stored_provenance = embedding_parse_provenance(value: row[:embedding_provenance])
              next unless embedding_compatible?(left: provenance, right: stored_provenance)

              vector = similarity_parse_vector(vector: row[:embedding])
              next unless embedding_valid?(vector: vector, provenance: stored_provenance, task: :document)

              similarity = similarity_cosine(vec_a: embedding, vec_b: vector)
              row.delete(:embedding)
              row.delete(:embedding_provenance)
              row[:distance] = 1.0 - similarity.clamp(-1.0, 1.0)
              row[:tags] = storage_deserialize_tags(tags: row[:tags])
              index = matches.bsearch_index do |match|
                ([match[:distance], match[:id]] <=> [row[:distance], row[:id]]) >= 0
              end || matches.length
              next if index >= limit

              matches.insert(index, row)
              matches.pop if matches.length > limit
            end
            matches
          end
        end
      end
    end
  end
end
