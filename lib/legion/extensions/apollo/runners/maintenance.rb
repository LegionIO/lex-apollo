# frozen_string_literal: true

require 'legion/data'
require 'legion/json'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/apollo/helpers/confidence'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/graph_query'
require 'legion/extensions/apollo/helpers/embedding'
require 'legion/extensions/apollo/helpers/storage'
require 'legion/extensions/apollo/runners/embedding'

module Legion
  module Extensions
    module Apollo
      module Runners
        module Maintenance
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Apollo::Helpers::Confidence
          include Legion::Extensions::Apollo::Helpers::Storage
          include Legion::Extensions::Apollo::Helpers::Embedding
          include Legion::Extensions::Apollo::Helpers::Similarity
          include Legion::Extensions::Apollo::Helpers::GraphQuery
          extend self

          def force_decay(factor: settings[:maintenance][:force_decay_factor], **)
            return { action: :force_decay, factor: factor } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
            return { success: false, error: 'invalid_factor' } unless factor.is_a?(Numeric) && factor.real? && factor.finite? && factor.between?(0.0, 1.0)

            decayed = Legion::Data::Model::Apollo::Entry
                      .exclude(status: 'archived')
                      .update(confidence: Sequel[:confidence] * factor)
            { success: true, decayed: decayed, factor: factor }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.force_decay')
            { success: false, decayed: 0, error: e.message }
          end

          def archive_stale(days: settings[:stale_days], **)
            return { action: :archive_stale, days: days } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
            return { success: false, error: 'invalid_days' } unless days.is_a?(Numeric) && days.real? && days.finite? && days >= 0

            now = Time.now
            cutoff = now - (days * 86_400)
            archived = Legion::Data::Model::Apollo::Entry
                       .exclude(status: 'archived')
                       .where(Sequel.function(:coalesce, :updated_at, :created_at) < cutoff)
                       .update(status: 'archived', updated_at: now)
            { success: true, archived: archived, days: days }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.archive_stale')
            { success: false, archived: 0, error: e.message }
          end

          def resolve_dispute(entry_id:, resolution:, **)
            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              return { action: :resolve_dispute, entry_id: entry_id, resolution: resolution }
            end

            target_status = case resolution.to_s
                            when 'accept', 'keep' then 'confirmed'
                            when 'reject' then 'archived'
                            end
            return { success: false, error: 'invalid_resolution', entry_id: entry_id } unless target_status

            Legion::Data::Model::Apollo::Entry.db.transaction do
              entry = Legion::Data::Model::Apollo::Entry.for_update.with_pk(entry_id)
              next({ success: false, error: 'entry_not_found', entry_id: entry_id }) unless entry
              next({ success: false, error: 'entry_not_disputed', entry_id: entry.id, status: entry.status }) unless entry.status == 'disputed'

              context = entry[:source_context]
              context = Legion::JSON.load(context) if context.is_a?(String)
              context ||= {}
              raise Sequel::Error, 'invalid_source_context' unless context.respond_to?(:transform_keys)

              context = context.transform_keys(&:to_sym)
              now = Time.now
              updates = { status: target_status, updated_at: now,
                          source_context: Legion::JSON.dump(context.merge(dispute_resolution: resolution.to_s)) }
              updates[:confirmed_at] = now if target_status == 'confirmed'
              entry.update(updates)
              { success: true, entry_id: entry.id, status: target_status, resolution: resolution }
            end
          rescue Sequel::Error, Legion::JSON::ParseError => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.resolve_dispute')
            { success: false, error: e.message, entry_id: entry_id }
          end

          def run_decay_cycle(alpha: settings[:power_law_alpha], min_confidence: settings[:decay_threshold], **)
            min_age_hours = settings[:decay_min_age_hours]
            cycle_alpha = alpha * (settings[:actors][:decay_interval].to_f / 86_400.0)

            log.debug("Apollo Maintenance.run_decay_cycle alpha=#{alpha} min_confidence=#{min_confidence} min_age_hours=#{min_age_hours}")
            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
              log.warn('Apollo Maintenance.run_decay_cycle skipped: apollo_data_not_available')
              return { success: false, decayed: 0, archived: 0, error: 'apollo_data_not_available' }
            end

            if Legion::Data::Model::Apollo::Entry.db.database_type == :sqlite
              return maintenance_decay_sqlite_entries(alpha: alpha, cycle_alpha: cycle_alpha,
                                                      min_confidence: min_confidence,
                                                      min_age_hours: min_age_hours)
            end

            age_days_expr = Sequel.lit(
              'GREATEST(EXTRACT(EPOCH FROM (NOW() - COALESCE(updated_at, created_at))) / 86400.0, 1.0)'
            )
            decay_factor = Sequel.lit(
              'POWER(CAST(? AS double precision) / (CAST(? AS double precision) + 1.0), ?)',
              age_days_expr, age_days_expr, cycle_alpha
            )

            min_age_filter = Sequel.lit(
              "COALESCE(updated_at, created_at) < NOW() - (? * INTERVAL '1 hour')",
              min_age_hours
            )

            decayed = Legion::Data::Model::Apollo::Entry
                      .exclude(status: 'archived')
                      .where(min_age_filter)
                      .update(confidence: Sequel[:confidence] * decay_factor)

            archived = Legion::Data::Model::Apollo::Entry
                       .where { confidence < min_confidence }
                       .where(min_age_filter)
                       .exclude(status: 'archived')
                       .update(status: 'archived')

            { success: true, decayed: decayed, archived: archived, alpha: alpha, threshold: min_confidence,
              min_age_hours: min_age_hours }
              .tap { |result| log.info("Apollo Maintenance.run_decay_cycle decayed=#{result[:decayed]} archived=#{result[:archived]} alpha=#{alpha} threshold=#{min_confidence}") } # rubocop:disable Layout/LineLength
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.run_decay_cycle')
            { success: false, decayed: 0, archived: 0, error: e.message }
          end

          def check_corroboration(**)
            missing = []
            missing << 'connection' unless data_connected? == true
            missing << 'entry' unless defined?(Legion::Data::Model::Apollo::Entry)
            missing << 'relation' unless defined?(Legion::Data::Model::Apollo::Relation)
            unless missing.empty?
              log.warn("Apollo Maintenance.check_corroboration skipped: apollo_data_not_available missing=#{missing.join(',')}")
              return { success: false, error: 'apollo_data_not_available' }
            end

            candidate_limit = settings[:corroboration][:candidate_limit]
            evidence_limit = settings[:corroboration][:evidence_limit]
            unless candidate_limit.is_a?(Integer) && candidate_limit.between?(1, Legion::Extensions::Apollo::MAX_CORROBORATION_CANDIDATES)
              raise ArgumentError, 'invalid corroboration candidate_limit'
            end
            unless evidence_limit.is_a?(Integer) && evidence_limit.between?(1, Legion::Extensions::Apollo::MAX_CORROBORATION_EVIDENCE)
              raise ArgumentError, 'invalid corroboration evidence_limit'
            end

            visible = Legion::Data::Model::Apollo::Entry.where(&current_entry).where(entry_visibility)
            candidates = visible.where(status: 'candidate').exclude(embedding: nil).exclude(embedding_space_id: nil)
                                .order(:id).limit(candidate_limit).all
            confirmed_ids = visible.where(status: 'confirmed').select(:id)
            log.debug("Apollo Maintenance.check_corroboration candidates=#{candidates.size}")

            promoted = 0
            candidates.each_with_index do |candidate, index|
              match = maintenance_corroboration_match_for(candidate: candidate, evidence_ids: confirmed_ids, limit: evidence_limit) ||
                      maintenance_bootstrap_match_for(candidate: candidate, candidates: candidates, candidate_index: index, limit: evidence_limit)
              next unless match

              promoted += 1 if maintenance_confirm_candidate(candidate: candidate, match: match)
            end

            { success: true, promoted: promoted, scanned: candidates.size }
              .tap { |result| log.info("Apollo Maintenance.check_corroboration scanned=#{result[:scanned]} promoted=#{result[:promoted]}") }
          rescue Sequel::Error, Legion::JSON::ParseError => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.check_corroboration')
            { success: false, error: e.message }
          end

          def reembed_entries(limit: settings[:maintenance][:reembed_limit],
                              after_id: nil, from_space_id: nil, legacy_only: true, **routing)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)
            return { success: false, error: 'invalid_limit' } unless limit.is_a?(Integer) && limit.between?(1, 1000)
            return { success: false, error: 'invalid_legacy_only' } unless [true, false].include?(legacy_only)

            entries = Legion::Data::Model::Apollo::Entry.exclude(status: 'archived').where(entry_visibility)
            entries = entries.where(embedding_space_id: nil) if legacy_only
            entries = entries.where(embedding_space_id: from_space_id) if from_space_id
            entries = entries.where(Sequel[:id] > after_id) unless after_id.nil?
            batch = entries.order(:id).limit(limit).all
            routing = routing.slice(:provider, :model, :instance, :dimensions)
            updated = 0
            skipped = 0
            failures = []
            batch.each do |entry|
              document = Legion::Extensions::Apollo::Runners::Embedding.generate(
                text: entry.content, task: :document, **routing
              )
              changed = entries.where(id: entry.id, content: entry.content).update(
                embedding: storage_serialize_embedding(vector: document[:vector]),
                embedding_provenance: storage_serialize_provenance(provenance: document[:provenance]),
                embedding_space_id: document[:provenance][:space_id], embedding_dimensions: document[:vector].length
              )
              changed.positive? ? updated += 1 : skipped += 1
            rescue Sequel::Error, Legion::LLM::LLMError, Legion::Extensions::Apollo::Helpers::Embedding::Error => e
              handle_exception(e, level: :error, operation: 'apollo.maintenance.reembed_entries', entry_id: entry.id)
              failures << { entry_id: entry.id, error: e.message }
            end
            { success: failures.empty?, scanned: batch.size, updated: updated, skipped: skipped,
              failures: failures, next_after_id: batch.size == limit ? batch.last.id : nil }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.maintenance.reembed_entries')
            { success: false, error: e.message }
          end

          private

          def maintenance_confirm_candidate(candidate:, match:, **)
            bootstrap = match.status != 'confirmed'
            updates = {
              status:       'confirmed',
              confirmed_at: Time.now,
              confidence:   confidence_apply_corroboration_boost(confidence: candidate.confidence),
              updated_at:   Time.now
            }
            updates[:source_context] = maintenance_bootstrap_confirmation_context(entry: candidate) if bootstrap
            Legion::Data::Model::Apollo::Entry.db.transaction do
              current = Legion::Data::Model::Apollo::Entry.where(id: [candidate.id, match.id]).where(&current_entry).where(entry_visibility)
              next false unless current.select_map(:id).size == 2

              candidate.update(updates)
              Legion::Data::Model::Apollo::Relation.create(
                from_entry_id: candidate.id,
                to_entry_id:   match.id,
                relation_type: 'similar_to',
                source_agent:  'system:corroboration',
                weight:        settings[:corroboration][:relation_weight]
              )
              true
            end
          end

          def maintenance_decay_sqlite_entries(alpha:, cycle_alpha:, min_confidence:, min_age_hours:, **)
            now = Time.now
            page_size = settings[:maintenance][:decay_page_size]
            raise ArgumentError, 'decay_page_size must be a positive integer' unless page_size.is_a?(Integer) && page_size.positive?

            cutoff = now - (min_age_hours * 3600)
            entries = Legion::Data::Model::Apollo::Entry.exclude(status: 'archived')
                                                        .where(Sequel.function(:coalesce, :updated_at, :created_at) < cutoff)
            decayed = 0
            archived = 0
            Legion::Data::Model::Apollo::Entry.db.transaction do
              entries.order(:id).paged_each(rows_per_fetch: page_size, strategy: :filter) do |entry|
                timestamp = entry[:updated_at] || entry[:created_at]
                age_days = [(now - timestamp.to_time) / 86_400.0, 1.0].max
                confidence = entry[:confidence].to_f * ((age_days / (age_days + 1.0))**cycle_alpha)
                updates = { confidence: confidence }
                if confidence < min_confidence
                  updates[:status] = 'archived'
                  archived += 1
                end
                Legion::Data::Model::Apollo::Entry.where(id: entry[:id]).update(updates)
                decayed += 1
              end
            end
            { success: true, decayed: decayed, archived: archived, alpha: alpha, threshold: min_confidence, min_age_hours: min_age_hours }
          end

          def maintenance_corroboration_match_for(candidate:, evidence_ids:, limit:, **)
            scope = candidate.access_scope || 'global'
            return nil if scope != 'global' && candidate.identity_principal_id.nil?

            provenance = embedding_parse_provenance(value: candidate[:embedding_provenance])
            vector = similarity_parse_vector(vector: candidate.embedding)
            return nil unless embedding_valid?(vector: vector, provenance: provenance, task: :document)

            evidence = Legion::Data::Model::Apollo::Entry
                       .where(id: evidence_ids, content_type: candidate.content_type,
                              knowledge_domain: candidate.knowledge_domain, access_scope: scope,
                              embedding_space_id: provenance[:space_id], embedding_dimensions: provenance[:dimensions])
                       .exclude(embedding: nil)
            evidence = evidence.where(entry_access_scope(requesting_principal_id: candidate.identity_principal_id)) unless scope == 'global'

            evidence.where(&current_entry).where(entry_visibility).order(:id).limit(limit).find do |entry|
              maintenance_corroborates?(candidate: candidate, entry: entry)
            end
          end

          def maintenance_bootstrap_match_for(candidate:, candidates:, candidate_index:, limit:)
            evidence_ids = candidates.drop(candidate_index + 1).map(&:id)
            return if evidence_ids.empty?

            maintenance_corroboration_match_for(candidate: candidate, evidence_ids: evidence_ids, limit: limit)
          end

          def maintenance_corroborates?(candidate:, entry:, **)
            return false if candidate.id == entry.id
            return false if maintenance_bootstrap_confirmation?(entry: entry)
            return false if maintenance_source_ids(entry: candidate).intersect?(maintenance_source_ids(entry: entry))

            both_known = maintenance_known_provider?(candidate.source_provider) && maintenance_known_provider?(entry.source_provider)
            return false if both_known && candidate.source_provider == entry.source_provider
            return false if candidate.source_channel && candidate.source_channel == entry.source_channel

            provenance = embedding_parse_provenance(value: candidate[:embedding_provenance])
            evidence_provenance = embedding_parse_provenance(value: entry[:embedding_provenance])
            vector = similarity_parse_vector(vector: entry.embedding)
            return false unless embedding_valid?(vector: vector, provenance: evidence_provenance, task: :document)
            return false unless embedding_compatible?(left: provenance, right: evidence_provenance)

            similarity = similarity_cosine(vec_a: candidate.embedding, vec_b: entry.embedding)
            similarity_above_corroboration_threshold?(similarity: similarity)
          end

          def maintenance_bootstrap_confirmation_context(entry:, **)
            context = entry[:source_context]
            context = Legion::JSON.load(context) if context.is_a?(String)
            context ||= {}
            raise Sequel::Error, 'invalid_source_context' unless context.respond_to?(:transform_keys)

            Legion::JSON.dump(context.transform_keys(&:to_sym).merge(corroboration_mode: 'bootstrap'))
          end

          def maintenance_bootstrap_confirmation?(entry:, **)
            return false unless entry.status == 'confirmed'

            context = entry[:source_context]
            context = Legion::JSON.load(context) if context.is_a?(String)
            context.is_a?(Hash) && context.transform_keys(&:to_sym)[:corroboration_mode] == 'bootstrap'
          end

          def maintenance_source_ids(entry:, **)
            context = entry[:source_context]
            context = Legion::JSON.load(context) if context.is_a?(String)
            [entry.id, *Array(context.is_a?(Hash) ? context.transform_keys(&:to_sym)[:source_entry_ids] : nil)].compact
          end

          def maintenance_known_provider?(provider)
            !provider.nil? && !provider.to_s.empty? && provider.to_s != 'unknown'
          end
        end
      end
    end
  end
end
