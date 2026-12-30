# frozen_string_literal: true

require 'legion/data'
require 'legion/json'
require 'legion/settings'
require 'legion/logging/helper'
require 'legion/extensions/apollo/helpers/search_inputs'
require 'legion/extensions/apollo/helpers/confidence'
require 'legion/extensions/apollo/helpers/embedding'
require 'legion/extensions/apollo/helpers/graph_query'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/storage'
require 'legion/extensions/apollo/helpers/tag_normalizer'
require 'legion/extensions/apollo/runners/contradictions'
require 'legion/extensions/apollo/runners/embedding'
require 'legion/extensions/apollo/runners/search'
module Legion
  module Extensions
    module Apollo
      module Runners
        module Knowledge
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Apollo::Helpers::Confidence
          include Legion::Extensions::Apollo::Helpers::TagNormalizer
          include Legion::Extensions::Apollo::Helpers::Storage
          include Legion::Extensions::Apollo::Helpers::Embedding
          include Legion::Extensions::Apollo::Helpers::Similarity
          include Legion::Extensions::Apollo::Helpers::GraphQuery
          extend self

          CONTENT_TYPE_ALIASES = {
            reasoning: :concept, analysis: :concept, explanation: :concept,
            text: :observation, general: :observation, note: :observation, summary: :observation,
            rule: :procedure, step: :procedure, instruction: :procedure,
            link: :association, relation: :association, connection: :association,
            inference: :association, implication: :association
          }.freeze
          UNSET = Object.new.freeze

          # Standalone Apollo clients can load the runners without the LegionIO host.
          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

            inputs = Legion::Extensions::Apollo::Helpers::SearchInputs

            definition :query_knowledge,
                       remote_invocable: false,
                       desc:             'Search Apollo knowledge using optional confidence, status and tag filters.',
                       inputs:           inputs.schema(field: :query, agent_id: { type: 'string' })
            definition :handle_query,
                       remote_invocable: false,
                       desc:             'Search Apollo by text or pass an empty query to browse recent entries.',
                       inputs:           inputs.schema(field: :query, agent_id: { type: 'string' })
            definition :retrieve_relevant,
                       remote_invocable: false,
                       desc:             'Retrieve Apollo entries relevant to the supplied text.',
                       inputs:           inputs.schema(field: :query, required: false, skip: { type: 'boolean' })
          end

          def store_knowledge(content:, content_type:, tags: [], source_agent: nil, context: {}, **options)
            return entry_rejection if entry_restricted?(payload: options.merge(tags: tags, context: context, content: content))

            content_type = knowledge_normalize_content_type(content_type)
            log.debug("Apollo Knowledge.store_knowledge content_type=#{content_type} tags=#{Array(tags).size} source_agent=#{source_agent || 'nil'}")

            # The loader records required files even when the optional Apollo
            # tables are absent. Loaded model constants also survive shutdown.
            # Check both the live global connection flag and the specific model.
            if data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return handle_ingest(content: content, content_type: content_type,
                                   tags: Array(tags), source_agent: source_agent, context: context, **options)
            end

            {
              action:       :store,
              content:      content,
              content_type: content_type,
              tags:         Array(tags),
              source_agent: source_agent,
              context:      context
            }
          end

          def query_knowledge(query:, limit: settings[:query][:default_limit],
                              min_confidence: settings[:query][:default_min_confidence],
                              status: settings[:query][:retrieval_statuses], tags: nil, **options)
            return entry_rejection if entry_restricted?(payload: options.merge(tags: tags, query: query))

            limit = Legion::Extensions::Apollo::Helpers::SearchInputs.normalize_limit(value: limit)
            log.debug("Apollo Knowledge.query_knowledge query_length=#{query.to_s.length} limit=#{limit} statuses=#{Array(status).join(',')} tags=#{Array(tags).size}") # rubocop:disable Layout/LineLength
            if data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return handle_query(query: query, limit: limit, min_confidence: min_confidence,
                                  status: status, tags: tags, **options)
            end

            {
              action:         :query,
              query:          query,
              limit:          limit,
              min_confidence: min_confidence,
              status:         Array(status).dup,
              tags:           tags
            }
          end

          def related_entries(entry_id:, relation_types: nil,
                              depth: settings[:graph][:default_depth], **options)
            return entry_rejection if entry_restricted?(payload: options)

            log.debug("Apollo Knowledge.related_entries entry_id=#{entry_id} depth=#{depth} relation_types=#{Array(relation_types).join(',')}")
            if data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return handle_traverse(entry_id: entry_id, depth: depth, relation_types: relation_types, **options)
            end

            {
              action:         :traverse,
              entry_id:       entry_id,
              relation_types: relation_types,
              depth:          depth
            }
          end

          def deprecate_entry(entry_id:, reason:, requesting_principal_id: nil, **)
            return { action: :deprecate, entry_id: entry_id, reason: reason } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)

            requesting_principal_id = knowledge_resolve_requesting_principal_id(requesting_principal_id)
            Legion::Data::Model::Apollo::Entry.db.transaction do
              entries = Legion::Data::Model::Apollo::Entry.for_update
              entries = entries.where(entry_access_scope(requesting_principal_id: requesting_principal_id)) if requesting_principal_id
              entry = entries.with_pk(entry_id)
              next({ success: false, error: 'entry_not_found', entry_id: entry_id }) unless entry

              context = entry[:source_context]
              context = Legion::JSON.load(context) if context.is_a?(String)
              context ||= {}
              raise Sequel::Error, 'invalid_source_context' unless context.respond_to?(:transform_keys)

              context = context.transform_keys(&:to_sym)
              unchanged = entry.status == 'archived' && context[:deprecation_reason] == reason
              unless unchanged
                entry.update(status: 'archived', source_context: Legion::JSON.dump(context.merge(deprecation_reason: reason)),
                             updated_at: Time.now)
              end
              { success: true, entry_id: entry.id, status: 'archived', updated: !unchanged, reason: reason }
            end
          rescue Sequel::Error, Legion::JSON::ParseError => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.deprecate_entry')
            { success: false, error: e.message, entry_id: entry_id }
          end

          def handle_ingest(content:, content_type: :observation, tags: [], source_agent: 'unknown', # rubocop:disable Metrics/ParameterLists
                            source_provider: nil, source_model: nil, source_channel: nil, knowledge_domain: nil,
                            submitted_by: nil, submitted_from: nil, content_hash: nil, context: {},
                            skip: false, access_scope: 'global', embedding: nil, embedding_provenance: nil,
                            identity_principal_id: Legion::Extensions::Apollo::Runners::Knowledge::UNSET,
                            identity_id: Legion::Extensions::Apollo::Runners::Knowledge::UNSET,
                            identity_canonical_name: Legion::Extensions::Apollo::Runners::Knowledge::UNSET, **options)
            return { status: :skipped } if skip

            input = options.merge(tags: tags, content: content, access_scope: access_scope, source_channel: source_channel, context: context)
            return entry_rejection if entry_restricted?(payload: input)

            identity = knowledge_resolve_process_identity(principal_id: identity_principal_id, identity_id: identity_id,
                                                          canonical_name: identity_canonical_name)
            access_scope = (access_scope || 'global').to_s
            ownership_error = knowledge_ownership_error(access_scope: access_scope, principal_id: identity[:principal_id])
            return ownership_error if ownership_error

            content = knowledge_normalize_text_input(content)
            content_type = knowledge_normalize_content_type(content_type.nil? ? :observation : content_type)
            log.debug("Apollo Knowledge.handle_ingest content_length=#{content.length} content_type=#{content_type} tags=#{Array(tags).size} source_agent=#{source_agent} source_channel=#{source_channel || 'nil'}") # rubocop:disable Layout/LineLength
            early_error = knowledge_ingest_early_return_error(content: content, content_type: content_type, tags: tags)
            return early_error if early_error

            hash = content_hash || Legion::Extensions::Apollo::Helpers::Writeback.content_hash(content: content)
            existing = knowledge_active_duplicate_for_hash(content_hash: hash, access_scope: access_scope,
                                                           identity_principal_id: identity[:principal_id])
            if existing
              return entry_rejection unless Legion::Data::Model::Apollo::Entry.where(entry_visibility).with_pk(existing.id)

              return { success: false, error: 'source_unavailable' } unless knowledge_refresh_duplicate_embedding(entry: existing)

              log.info("Apollo Knowledge.handle_ingest deduped entry_id=#{existing.id} source_agent=#{source_agent}")
              return { success: true, entry_id: existing.id, deduped: true }
            end

            document = Legion::Extensions::Apollo::Runners::Embedding.document(
              text: content, vector: embedding, provenance: embedding_provenance
            )
            metadata = knowledge_ingest_metadata(tags: tags, knowledge_domain: knowledge_domain, source_agent: source_agent,
                                                 source_provider: source_provider, source_channel: source_channel,
                                                 submitted_by: submitted_by, submitted_from: submitted_from,
                                                 access_scope: access_scope,
                                                 identity_principal_id: identity[:principal_id],
                                                 identity_id: identity[:identity_id],
                                                 identity_canonical_name: identity[:canonical_name])

            context = (context.is_a?(Hash) ? context : {}).merge(source_model: source_model) unless source_model.nil?
            metadata[:is_latest] = options.fetch(:is_latest, true) == true
            result = knowledge_persist_ingest(content: content, content_type: content_type.to_s, context: context,
                                              metadata: metadata, content_hash: hash,
                                              embedding: document[:vector], provenance: document[:provenance])
            knowledge_schedule_contradiction_detection(entry_id: result[:entry_id])
            log.debug("Apollo Knowledge.handle_ingest complete entry_id=#{result[:entry_id]} corroborated=#{result[:corroborated]}")
            result
          rescue Sequel::Error, Legion::LLM::LLMError, Legion::Extensions::Apollo::Helpers::Embedding::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.handle_ingest')
            { success: false, error: e.message }
          end

          def handle_query(query:, # rubocop:disable Metrics/ParameterLists
                           limit: settings[:query][:default_limit],
                           min_confidence: settings[:query][:default_min_confidence],
                           status: Legion::Extensions::Apollo::Runners::Knowledge::UNSET, tags: nil, tag_match: settings[:query][:tag_match],
                           exclude_source_agents: [], domain: nil, agent_id: 'unknown',
                           requesting_principal_id: nil, **options)
            error = knowledge_query_error(options: options, query: query, tags: tags, tag_match: tag_match)
            return error if error

            limit = Legion::Extensions::Apollo::Helpers::SearchInputs.normalize_limit(value: limit)
            requesting_principal_id = knowledge_resolve_requesting_principal_id(requesting_principal_id)
            query = knowledge_normalize_text_input(query)
            status_defaulted = status.equal?(Legion::Extensions::Apollo::Runners::Knowledge::UNSET)
            requested_status = status_defaulted ? settings[:query][:semantic_statuses] : status
            log.debug("Apollo Knowledge.handle_query query_length=#{query.length} limit=#{limit} statuses=#{requested_status.inspect} status_defaulted=#{status_defaulted} domain=#{domain.inspect} agent_id=#{agent_id}") # rubocop:disable Layout/LineLength
            if knowledge_browse_query?(query)
              return knowledge_list_entries_chronologically(query: query, limit: limit, status: requested_status,
                                                            status_defaulted: status_defaulted, tags: tags, domain: domain,
                                                            requesting_principal_id: requesting_principal_id, min_confidence: min_confidence,
                                                            tag_match: tag_match, exclude_source_agents: exclude_source_agents)
            end

            unless defined?(Legion::Data::Model::Apollo::AccessLog)
              log.warn('Apollo Knowledge.handle_query skipped: apollo_data_not_available missing=access_log')
              return { success: false, error: 'apollo_data_not_available' }
            end

            embedding = Legion::Extensions::Apollo::Runners::Embedding.generate(text: query, task: :query)

            query_options = {
              limit: limit, min_confidence: min_confidence,
              statuses: Array(requested_status).map(&:to_s), tags: Array(tags).map(&:to_s),
              tag_match: tag_match, exclude_source_agents: Array(exclude_source_agents).map(&:to_s),
              domain: domain&.to_s, requesting_principal_id: requesting_principal_id&.to_i
            }
            search = Legion::Extensions::Apollo::Runners::Search.semantic_search(
              embedding: embedding[:vector], provenance: embedding[:provenance], **query_options
            )
            return search if search[:success] == false

            entries = search.fetch(:entries)

            entries = entries.select do |entry|
              knowledge_boost_entry_after_query(entry: entry, requesting_principal_id: requesting_principal_id) == 1
            end
            entries = knowledge_current_results(entries: entries, requesting_principal_id: requesting_principal_id)

            knowledge_record_query_access(entry_id: entries.first[:id], agent_id: agent_id) if entries.any?

            formatted = entries.map { |entry| knowledge_format_entry(entry: entry) }

            log.info("Apollo Knowledge.handle_query results=#{formatted.size} mode=semantic agent_id=#{agent_id}")
            { success: true, entries: formatted, count: formatted.size }
          rescue Sequel::Error, Legion::JSON::ParseError, Legion::LLM::LLMError, Legion::Extensions::Apollo::Helpers::Embedding::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.handle_query')
            { success: false, error: e.message }
          end

          def handle_traverse(entry_id:, depth: settings[:graph][:default_depth],
                              relation_types: nil,
                              agent_id: 'unknown', requesting_principal_id: nil, **options)
            return entry_rejection if entry_restricted?(payload: options)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)

            return { success: false, error: 'apollo_data_not_available' } unless defined?(Legion::Data::Model::Apollo::Relation)

            if agent_id != 'unknown' && !defined?(Legion::Data::Model::Apollo::AccessLog)
              log.warn('Apollo Knowledge.handle_traverse skipped: apollo_data_not_available missing=access_log')
              return { success: false, error: 'apollo_data_not_available' }
            end

            log.debug("Apollo Knowledge.handle_traverse entry_id=#{entry_id} depth=#{depth} relation_types=#{Array(relation_types).join(',')} agent_id=#{agent_id}") # rubocop:disable Layout/LineLength
            # Keep traversal limited to the supported relation vocabulary.
            if relation_types
              allowed = Legion::Extensions::Apollo::Helpers::Confidence::RELATION_TYPES
              relation_types = relation_types.map(&:to_s).select { |type| allowed.include?(type) }
            end

            requesting_principal_id = knowledge_resolve_requesting_principal_id(requesting_principal_id)
            entries = graph_traverse(entry_id: entry_id, depth: depth, relation_types: relation_types,
                                     requesting_principal_id: requesting_principal_id, spread_factor: settings[:graph][:spread_factor],
                                     min_activation: settings[:graph][:min_activation])

            if entries.any? && agent_id != 'unknown'
              Legion::Data::Model::Apollo::AccessLog.create(
                entry_id: entry_id, agent_id: agent_id, action: 'query'
              )
            end

            formatted = entries.map do |entry|
              knowledge_format_entry(entry: entry).except(:distance).merge(depth: entry[:depth], activation: entry[:activation])
            end

            log.info("Apollo Knowledge.handle_traverse results=#{formatted.size} entry_id=#{entry_id}")
            { success: true, entries: formatted, count: formatted.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.handle_traverse')
            { success: false, error: e.message }
          end

          def redistribute_knowledge(agent_id:, min_confidence: settings[:query][:redistribute_min_confidence], **)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)

            log.debug("Apollo Knowledge.redistribute_knowledge agent_id=#{agent_id} min_confidence=#{min_confidence}")
            published = Legion::Data::Model::Apollo::Entry.where(source_agent: agent_id, status: 'confirmed', access_scope: 'global')
            entries = published.where(&current_entry).where(entry_visibility).where { confidence > min_confidence }.all

            return { success: true, redistributed: 0 } if entries.empty?

            store = (Legion::Extensions::Agentic::Memory::Trace.shared_store if defined?(Legion::Extensions::Agentic::Memory::Trace))
            return { success: false, error: 'memory_trace_not_available', redistributed: 0 } unless store

            redistributed = 0
            entries.each do |entry|
              tags = storage_deserialize_tags(tags: entry.tags)
              trace = Legion::Extensions::Agentic::Memory::Trace::Helpers::Trace.new_trace(
                type:            :semantic,
                content_payload: { content: entry.content, source_agent: agent_id,
                                   content_type: entry.content_type, tags: tags },
                strength:        entry.confidence.to_f,
                domain_tag:      tags.first || 'general'
              )
              store.store(trace)
              redistributed += 1
            end

            log.info("[apollo] redistributed #{redistributed} entries from departing agent=#{agent_id}")
            { success: true, redistributed: redistributed, agent_id: agent_id }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.redistribute_knowledge')
            { success: false, error: e.message }
          end

          def retrieve_relevant(query: nil, # rubocop:disable Metrics/ParameterLists
                                limit: settings[:query][:retrieval_limit],
                                min_confidence: settings[:query][:default_min_confidence],
                                status: settings[:query][:retrieval_statuses], tags: nil, tag_match: settings[:query][:tag_match],
                                exclude_source_agents: [], domain: nil,
                                skip: false, requesting_principal_id: nil, **options)
            return { status: :skipped } if skip

            error = knowledge_query_error(options: options, query: query, tags: tags, tag_match: tag_match)
            return error if error

            limit = Legion::Extensions::Apollo::Helpers::SearchInputs.normalize_limit(value: limit)
            requesting_principal_id = knowledge_resolve_requesting_principal_id(requesting_principal_id)
            query = knowledge_normalize_text_input(query)
            log.debug("Apollo Knowledge.retrieve_relevant query_length=#{query.length} limit=#{limit} min_confidence=#{min_confidence} tags=#{Array(tags).size} domain=#{domain.inspect}") # rubocop:disable Layout/LineLength
            return { success: true, entries: [], count: 0 } if query.to_s.strip.empty?

            embedding = Legion::Extensions::Apollo::Runners::Embedding.generate(text: query, task: :query)

            query_options = {
              limit: limit, min_confidence: min_confidence,
              statuses: Array(status).map(&:to_s), tags: Array(tags).map(&:to_s),
              tag_match: tag_match, exclude_source_agents: Array(exclude_source_agents).map(&:to_s),
              domain: domain&.to_s, requesting_principal_id: requesting_principal_id&.to_i
            }
            query_options[:entry_ids] = options[:entry_ids] if options.key?(:entry_ids)
            search = Legion::Extensions::Apollo::Runners::Search.semantic_search(
              embedding: embedding[:vector], provenance: embedding[:provenance], **query_options
            )
            return search if search[:success] == false

            entries = search.fetch(:entries)

            entries = entries.select do |entry|
              knowledge_boost_entry_after_query(entry: entry, requesting_principal_id: requesting_principal_id, count_access: false) == 1
            end
            entries = knowledge_current_results(entries: entries, requesting_principal_id: requesting_principal_id)

            formatted = entries.map { |entry| knowledge_format_entry(entry: entry) }

            log.info("Apollo Knowledge.retrieve_relevant results=#{formatted.size} limit=#{limit}")
            { success: true, entries: formatted, count: formatted.size }
          rescue Sequel::Error, Legion::JSON::ParseError, Legion::LLM::LLMError, Legion::Extensions::Apollo::Helpers::Embedding::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.retrieve_relevant')
            { success: false, error: e.message }
          end

          def prepare_mesh_export(target_domain:, source_agent: nil, min_confidence: settings[:query][:mesh_export_min_confidence], limit: settings[:query][:mesh_export_limit], **) # rubocop:disable Layout/LineLength
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)

            log.debug("Apollo Knowledge.prepare_mesh_export target_domain=#{target_domain} min_confidence=#{min_confidence} limit=#{limit}")
            allowed = settings[:domain_isolation][target_domain.to_sym]

            entries = Legion::Data::Model::Apollo::Entry
                      .where(&current_entry).where(status: 'confirmed', access_scope: 'global')
                      .where { confidence >= min_confidence }
                      .limit(limit)

            entries = entries.where(source_agent: source_agent) unless source_agent.nil?
            entries = entries.where(knowledge_domain: Array(allowed)) unless allowed.nil? || allowed.to_s == 'all'

            selected = entries.where(entry_visibility).all.map(&:values)
            formatted = knowledge_current_results(entries: selected).map do |entry|
              knowledge_format_entry(entry: entry).except(:distance)
            end

            { success: true, entries: formatted, count: formatted.size, target_domain: target_domain }
              .tap { |result| log.info("Apollo Knowledge.prepare_mesh_export results=#{result[:count]} target_domain=#{target_domain}") }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.prepare_mesh_export')
            { success: false, error: e.message }
          end

          def handle_erasure_request(agent_id:, **)
            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return { deleted: 0, redacted: 0, error: 'apollo_data_not_available' }
            end

            log.warn("Apollo Knowledge.handle_erasure_request agent_id=#{agent_id}")

            Legion::Data::Model::Apollo::Entry.db.transaction do
              deleted = Legion::Data::Model::Apollo::Entry.where(source_agent: agent_id).exclude(status: 'confirmed').delete
              redacted = Legion::Data::Model::Apollo::Entry.where(source_agent: agent_id, status: 'confirmed')
                                                           .update(source_agent: 'redacted', source_provider: nil, source_channel: nil,
                                                                   identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil)

              log.info("Apollo Knowledge.handle_erasure_request deleted=#{deleted} redacted=#{redacted} agent_id=#{agent_id}")
              { deleted: deleted, redacted: redacted, agent_id: agent_id }
            end
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.handle_erasure_request')
            { deleted: 0, redacted: 0, error: e.message }
          end

          private

          def knowledge_ownership_error(access_scope:, principal_id:, **)
            return { success: false, error: 'invalid_access_scope' } unless %w[global private team].include?(access_scope)
            return if access_scope == 'global' || (principal_id.is_a?(Integer) && principal_id.positive?)

            { success: false, error: 'identity_required' }
          end

          def knowledge_query_error(options:, query:, tags:, tag_match:, **)
            return entry_rejection if entry_restricted?(payload: options.merge(tags: tags, query: query))
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
            return if %w[any all].include?(tag_match.to_s)

            { success: false, error: 'invalid_tag_match' }
          end

          def knowledge_persist_ingest(content:, content_type:, context:, metadata:, content_hash:, embedding:, provenance:, **)
            # Embedding generation runs outside the transaction and can outlive
            # the global data connection.
            raise Sequel::Error, 'apollo_data_not_available' unless data_connected? == true

            Legion::Data::Model::Apollo::Entry.db.transaction do
              corroborated, existing_id = knowledge_find_corroboration(
                embedding: embedding, provenance: provenance, content_type: content_type, metadata: metadata
              )
              unless corroborated
                existing_id = knowledge_create_candidate_entry(
                  content: content, content_type: content_type, context: context,
                  metadata: metadata, content_hash: content_hash, embedding: embedding, provenance: provenance
                )
              end
              raise Sequel::Error, 'entry_persistence_failed' unless existing_id

              knowledge_record_expertise(source_agent: metadata[:source_agent], domain: metadata[:domain])
              Legion::Data::Model::Apollo::AccessLog.create(
                entry_id: existing_id, agent_id: metadata[:source_agent], action: 'ingest'
              )
              { success: true, entry_id: existing_id, status: corroborated ? 'corroborated' : 'candidate',
                corroborated: corroborated, contradictions: [] }
            end
          end

          def knowledge_ingest_early_return_error(content:, content_type:, tags:)
            if content.strip.empty?
              safe_tags = Array(tags).map(&:to_s).map { |t| t.gsub(/[\r\n]+/, ' ') }
              log.warn('[apollo][handle_ingest] early-return: content is required ' \
                       "content_type=#{content_type} tags=#{safe_tags.inspect}")
              return { success: false, error: 'content is required' }
            end

            missing = []
            missing << 'connection' unless data_connected? == true
            missing << 'entry' unless defined?(Legion::Data::Model::Apollo::Entry)
            missing << 'expertise' unless defined?(Legion::Data::Model::Apollo::Expertise)
            missing << 'access_log' unless defined?(Legion::Data::Model::Apollo::AccessLog)
            return nil if missing.empty?

            log.warn('[apollo][handle_ingest] early-return: apollo_data_not_available ' \
                     "content_type=#{content_type} missing=#{missing.join(',')}")
            { success: false, error: 'apollo_data_not_available' }
          end

          def knowledge_normalize_content_type(raw)
            sym = raw.to_s.delete_prefix(':').gsub(%r{[/\s]}, '_').strip.downcase.to_sym
            sym = Legion::Extensions::Apollo::Runners::Knowledge::CONTENT_TYPE_ALIASES.fetch(sym, sym)
            Legion::Extensions::Apollo::Helpers::Confidence::CONTENT_TYPES.include?(sym) ? sym : :observation
          end

          def knowledge_normalize_text_input(value)
            text = case value
                   when Array then value.map { |part| knowledge_normalize_text_input(part).strip }.reject(&:empty?).join("\n")
                   when Hash
                     fields = value.transform_keys(&:to_sym)
                     key = %i[text content query prompt message input value summary].find { |name| fields.key?(name) }
                     knowledge_normalize_text_input(key ? fields[key] : fields.values)
                   else value.to_s
                   end
            knowledge_sanitize_for_postgres(text)
          end

          def knowledge_sanitize_for_postgres(value)
            return value unless value.is_a?(String)

            string = value.encoding == Encoding::UTF_8 ? value.dup : value.dup.force_encoding(Encoding::UTF_8)
            changed = string.include?("\x00") || !string.valid_encoding?
            string = string.scrub('') unless string.valid_encoding?
            sanitized = string.delete("\x00")
            log.debug("Apollo Knowledge.sanitize_for_postgres sanitized original_length=#{value.bytesize} sanitized_length=#{sanitized.bytesize}") if changed
            sanitized
          end

          def knowledge_truncate_for_column(value, max_length)
            return nil if value.nil?

            knowledge_normalize_text_input(value)[0, max_length]
          end

          def knowledge_active_duplicate_for_hash(content_hash:, access_scope: nil, identity_principal_id: nil, **)
            return nil unless content_hash

            entries = Legion::Data::Model::Apollo::Entry.where(content_hash: content_hash, access_scope: access_scope).where(&current_entry)

            entries = entries.where(identity_principal_id: identity_principal_id) if access_scope != 'global'

            existing = entries.first
            log.debug("Apollo Knowledge.active_duplicate_for_hash matched entry_id=#{existing.id}") if existing
            existing
          end

          def knowledge_refresh_duplicate_embedding(entry:, **)
            model = Legion::Data::Model::Apollo::Entry
            database = model.db
            provenance = embedding_parse_provenance(value: entry[:embedding_provenance])
            vector = similarity_parse_vector(vector: entry[:embedding])
            updates = { updated_at: Time.now }
            unless embedding_valid?(vector: vector, provenance: provenance, task: :document)
              document = Legion::Extensions::Apollo::Runners::Embedding.generate(text: entry.content, task: :document)
              updates.merge!(
                embedding: storage_serialize_embedding(vector: document[:vector]),
                embedding_provenance: storage_serialize_provenance(provenance: document[:provenance]),
                embedding_space_id: document[:provenance][:space_id], embedding_dimensions: document[:vector].length
              )
            end
            raise Sequel::Error, 'apollo_data_not_available' unless data_connected? == true && database.equal?(data_connection) && database.equal?(model.db)

            database.transaction do
              knowledge_boost_entry_after_query(entry: entry, count_access: false, updates: updates) == 1
            end
          end

          def knowledge_ingest_metadata(tags:, knowledge_domain:, source_agent:, source_provider:, source_channel:, # rubocop:disable Metrics/ParameterLists
                                        submitted_by:, submitted_from:, access_scope: 'global',
                                        identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil)
            tag_array = tag_normalize_all(tags: tags)
            agent = knowledge_truncate_for_column(source_agent, 50) || 'unknown'

            { tags:                    tag_array,
              domain:                  knowledge_truncate_for_column(knowledge_domain || tag_array.first || 'general', 50),
              source_agent:            agent,
              source_provider:         knowledge_truncate_for_column(source_provider || knowledge_derive_provider_from_agent(agent), 50),
              source_channel:          knowledge_truncate_for_column(source_channel, 100),
              submitted_by:            knowledge_truncate_for_column(submitted_by, 255),
              submitted_from:          knowledge_truncate_for_column(submitted_from, 255),
              access_scope:            (access_scope || 'global').to_s,
              identity_principal_id:   identity_principal_id.is_a?(Integer) ? identity_principal_id : nil,
              identity_id:             identity_id.is_a?(Integer) ? identity_id : nil,
              identity_canonical_name: identity_canonical_name&.to_s&.slice(0, 255) }
          end

          def knowledge_create_candidate_entry(content:, content_type:, context:, metadata:, content_hash:, embedding:, provenance:, **)
            new_entry = Legion::Data::Model::Apollo::Entry.db.transaction(savepoint: true) do
              Legion::Data::Model::Apollo::Entry.create(
                content:                 content,
                content_type:            content_type,
                confidence:              settings[:confidence][:initial],
                source_agent:            metadata[:source_agent],
                source_provider:         metadata[:source_provider],
                source_channel:          metadata[:source_channel],
                source_context:          Legion::JSON.dump(context.is_a?(Hash) ? context : {}),
                tags:                    storage_serialize_tags(tags: metadata[:tags]),
                status:                  'candidate',
                is_latest:               metadata.fetch(:is_latest, true),
                knowledge_domain:        metadata[:domain],
                submitted_by:            metadata[:submitted_by],
                submitted_from:          metadata[:submitted_from],
                content_hash:            content_hash,
                access_scope:            metadata[:access_scope] || 'global',
                identity_principal_id:   metadata[:identity_principal_id],
                identity_id:             metadata[:identity_id],
                identity_canonical_name: metadata[:identity_canonical_name],
                embedding:               storage_serialize_embedding(vector: embedding),
                embedding_provenance:    storage_serialize_provenance(provenance: provenance),
                embedding_space_id:      provenance[:space_id],
                embedding_dimensions:    embedding.length
              )
            end
            log.info("Apollo Knowledge.handle_ingest created entry_id=#{new_entry.id} status=candidate domain=#{metadata[:domain]} source_agent=#{metadata[:source_agent]} access_scope=#{metadata[:access_scope]}") # rubocop:disable Layout/LineLength
            new_entry.id
          rescue Sequel::UniqueConstraintViolation => e
            winner_scope = Legion::Data::Model::Apollo::Entry.where(content_hash: content_hash,
                                                                    access_scope: metadata[:access_scope]).where(&current_entry)
            winner_scope = winner_scope.where(identity_principal_id: metadata[:identity_principal_id]) if metadata[:access_scope] != 'global'
            winner = winner_scope.where(entry_visibility).first
            raise unless winner

            handle_exception(e, level: :warn, operation: :apollo_duplicate_candidate)
            winner.id
          end

          def knowledge_browse_query?(query)
            text = query.to_s.strip
            text.empty? || text.length < settings[:query][:min_semantic_chars]
          end

          def knowledge_list_entries_chronologically(query:, limit:, status:, status_defaulted:, tags:, domain:, # rubocop:disable Metrics/ParameterLists
                                                     min_confidence:, tag_match:, requesting_principal_id: nil, exclude_source_agents: [], **)
            log.debug("Apollo Knowledge.list_entries_chronologically limit=#{limit} statuses=#{Array(status).join(',')} status_defaulted=#{status_defaulted} tags=#{Array(tags).size} domain=#{domain || 'nil'}") # rubocop:disable Layout/LineLength
            entries = Legion::Data::Model::Apollo::Entry.where(&current_entry)
                                                        .where(entry_visibility(requesting_principal_id: requesting_principal_id))
            requested = Array(status).map(&:to_s).reject(&:empty?)
            entries = entries.where(status: requested) unless status_defaulted || requested.empty?
            entries = entries.where(storage_tag_filter(tags: tags, tag_match: tag_match)) unless Array(tags).empty?
            entries = entries.where { confidence >= min_confidence }
            if Array(exclude_source_agents).any?
              excluded = Array(exclude_source_agents).map(&:to_s)
              entries = entries.where { (source_agent =~ nil) | (source_agent !~ excluded) }
            end
            entries = entries.where(knowledge_domain: domain) unless domain.to_s.empty?

            formatted = entries.reverse_order(:created_at).limit(limit).all.map do |entry|
              knowledge_format_entry(entry: entry.values)
            end
            log.info("Apollo Knowledge.list_entries_chronologically results=#{formatted.size}")
            { success: true, mode: :browse, query: query, entries: formatted, count: formatted.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.knowledge.list_entries_chronologically')
            { success: false, error: e.message }
          end

          def knowledge_format_entry(entry:, **)
            { id: entry[:id], content: entry[:content], content_type: entry[:content_type],
              confidence: entry[:confidence], distance: entry[:distance]&.to_f,
              tags: storage_deserialize_tags(tags: entry[:tags]), source_agent: entry[:source_agent],
              knowledge_domain: entry[:knowledge_domain], source_provider: entry[:source_provider],
              source_channel: entry[:source_channel], source_context: knowledge_source_context(entry: entry), content_hash: entry[:content_hash] }
          end

          def knowledge_source_context(entry:, **)
            context = entry[:source_context]
            context.is_a?(String) ? Legion::JSON.load(context) : context
          end

          def knowledge_current_results(entries:, requesting_principal_id: nil, **)
            return [] if entries.empty?

            ids = Legion::Data::Model::Apollo::Entry.where(id: entries.map { |entry| entry[:id] }).where(&current_entry)
                                                    .where(entry_visibility(requesting_principal_id: requesting_principal_id)).select_map(:id)
            entries.select { |entry| ids.include?(entry[:id]) }
          end

          def knowledge_record_query_access(entry_id:, agent_id:)
            Legion::Data::Model::Apollo::AccessLog.create(
              entry_id: entry_id, agent_id: agent_id, action: 'query'
            )
          end

          def knowledge_boost_entry_after_query(entry:, requesting_principal_id: nil, count_access: true, updates: {}, **)
            model = Legion::Data::Model::Apollo::Entry
            boost = settings[:confidence][:retrieval_boost]
            # No FROM: these columns are the UPDATE target's current values,
            # never a second table snapshot. A NULL confidence stays NULL.
            confidence = case model.db.database_type
                         when :postgres then model.dataset.from.select { |column| column.least(column.confidence + boost, 1.0) }
                         when :sqlite then model.dataset.from.select { |column| column.min(column.confidence + boost, 1.0) }
                         else raise ArgumentError, 'unsupported Apollo adapter'
                         end
            confidence = confidence.where { |column| column.confidence !~ nil }
            fields = updates.merge(confidence: confidence, updated_at: Time.now)
            fields[:access_count] = model.dataset.unqualified_column_for(:access_count) + 1 if count_access
            model.where(id: entry[:id], content: entry[:content], content_hash: entry[:content_hash],
                        access_scope: entry[:access_scope], identity_principal_id: entry[:identity_principal_id])
                 .where(&current_entry).where(entry_visibility(requesting_principal_id: requesting_principal_id)).update(fields)
          end

          def knowledge_schedule_contradiction_detection(entry_id:, **)
            return unless settings[:contradiction][:enabled] == true

            Legion::Extensions::Apollo::Runners::Contradictions.enqueue(entry_id: entry_id)
            log.debug("Apollo Knowledge.schedule_contradiction_detection enqueued entry_id=#{entry_id}")
          rescue ThreadError => e
            handle_exception(e, level: :warn, operation: 'apollo.knowledge.schedule_contradiction_detection')
          end

          def knowledge_find_corroboration(embedding:, provenance:, content_type:, metadata:, **)
            return [false, nil] unless embedding
            return [false, nil] if metadata[:access_scope] != 'global' && metadata[:identity_principal_id].nil?

            source_agent = metadata[:source_agent]
            source_channel = metadata[:source_channel]
            scan_limit = settings[:corroboration][:scan_limit]
            # Candidate evidence is retained for the bounded maintenance bootstrap scan.
            existing = Legion::Data::Model::Apollo::Entry
                       .where(content_type: content_type, knowledge_domain: metadata[:domain],
                              access_scope: metadata[:access_scope], status: 'confirmed',
                              embedding_space_id: provenance[:space_id], embedding_dimensions: provenance[:dimensions])
                       .exclude(embedding: nil)
            existing = existing.where(identity_principal_id: metadata[:identity_principal_id]) if metadata[:access_scope] != 'global'
            existing = existing.where(&current_entry).where(entry_visibility).limit(scan_limit)

            existing.each do |entry|
              stored_provenance = embedding_parse_provenance(value: entry[:embedding_provenance])
              stored_vector = similarity_parse_vector(vector: entry.embedding)
              next unless embedding_valid?(vector: stored_vector, provenance: stored_provenance, task: :document)
              next unless embedding_compatible?(left: provenance, right: stored_provenance)

              sim = similarity_cosine(vec_a: embedding, vec_b: stored_vector)
              next unless similarity_above_corroboration_threshold?(similarity: sim)

              same_provider_wt = settings[:corroboration][:same_provider_weight]
              weight = knowledge_same_source_provider?(source_agent, entry) ? same_provider_wt : 1.0

              # Reject corroboration entirely if same channel (same data source)
              if source_channel
                existing_channel = entry.source_channel
                weight = 0.0 if existing_channel && existing_channel == source_channel
              end
              next if weight.zero?

              entry.update(
                confidence: confidence_apply_corroboration_boost(confidence: entry.confidence, weight: weight),
                updated_at: Time.now
              )
              log.info("Apollo Knowledge.find_corroboration matched entry_id=#{entry.id} source_agent=#{source_agent} similarity=#{sim}")
              return [true, entry.id]
            end

            log.debug("Apollo Knowledge.find_corroboration no_match source_agent=#{source_agent}")
            [false, nil]
          end

          def knowledge_same_source_provider?(submitting_agent, entry)
            stored = entry.source_provider
            return false if stored.nil? || stored.to_s.empty? || stored.to_s == 'unknown'

            knowledge_derive_provider_from_agent(submitting_agent) == stored.to_s
          end

          def knowledge_derive_provider_from_agent(source_agent)
            return 'unknown' if source_agent.nil? || source_agent == 'unknown'

            provider = source_agent.to_s.split(/[-_]/).first.downcase
            %w[claude openai gemini human system].include?(provider) ? provider : 'unknown'
          end

          def knowledge_record_expertise(source_agent:, domain:, **)
            log.debug("Apollo Knowledge.record_expertise source_agent=#{source_agent} domain=#{domain}")
            expertise = Legion::Data::Model::Apollo::Expertise
                        .where(agent_id: source_agent, domain: domain).first
            if expertise
              expertise.update(entry_count: expertise.entry_count + 1, last_active_at: Time.now)
            else
              Legion::Data::Model::Apollo::Expertise.create(
                agent_id: source_agent, domain: domain,
                proficiency: settings[:expertise][:initial_proficiency],
                entry_count: 1, last_active_at: Time.now
              )
            end
          end

          def knowledge_resolve_process_identity(principal_id: Legion::Extensions::Apollo::Runners::Knowledge::UNSET,
                                                 identity_id: Legion::Extensions::Apollo::Runners::Knowledge::UNSET,
                                                 canonical_name: Legion::Extensions::Apollo::Runners::Knowledge::UNSET, **)
            unless principal_id.equal?(Legion::Extensions::Apollo::Runners::Knowledge::UNSET)
              return { principal_id:   principal_id,
                       identity_id:    identity_id.equal?(Legion::Extensions::Apollo::Runners::Knowledge::UNSET) ? nil : identity_id,
                       canonical_name: canonical_name.equal?(Legion::Extensions::Apollo::Runners::Knowledge::UNSET) ? nil : canonical_name }
            end
            return { principal_id: nil, identity_id: nil, canonical_name: nil } unless defined?(Legion::Identity::Process)

            {
              principal_id:   Legion::Identity::Process.db_principal_id,
              identity_id:    Legion::Identity::Process.db_identity_id,
              canonical_name: Legion::Identity::Process.canonical_name
            }
          end

          def knowledge_resolve_requesting_principal_id(explicit_value)
            return explicit_value if explicit_value
            return nil unless defined?(Legion::Identity::Process)

            Legion::Identity::Process.db_principal_id
          end
        end
      end
    end
  end
end
