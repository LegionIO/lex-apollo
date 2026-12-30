# frozen_string_literal: true

require 'legion/data'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/apollo/helpers/expertise_coverage'

module Legion
  module Extensions
    module Apollo
      module Runners
        module Expertise
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Apollo::Helpers::ExpertiseCoverage

          private :current_entries, :evidence_pairs, :current_expertise, :sole_domains
          extend self

          def get_expertise(domain:, min_proficiency: settings[:expertise][:initial_proficiency], **)
            return { success: false, error: 'apollo_data_not_available' } unless expertise_models_ready?

            entries = current_expertise(expertise: Legion::Data::Model::Apollo::Expertise).where(domain: domain).where do
              proficiency >= min_proficiency
            end.reverse_order(:proficiency).all
            formatted = entries.map(&:values)
            { success: true, domain: domain, min_proficiency: min_proficiency, entries: formatted, count: formatted.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.get_expertise', domain: domain)
            { success: false, error: e.message, entries: [], count: 0 }
          end

          def domains_at_risk(min_agents: settings[:expertise][:min_agents_at_risk], **)
            return { success: false, error: 'apollo_data_not_available' } unless expertise_models_ready?

            domains = current_expertise(expertise: Legion::Data::Model::Apollo::Expertise)
                      .select_group(:domain).select_append { count(agent_id).distinct.as(:agent_count) }
                      .having { count(agent_id).distinct < min_agents }.order(:domain).naked.all
            { success: true, min_agents: min_agents, domains: domains, count: domains.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.domains_at_risk')
            { success: false, error: e.message, domains: [], count: 0 }
          end

          def agent_profile(agent_id:, **)
            return { success: false, error: 'apollo_data_not_available' } unless expertise_models_ready?

            entries = current_expertise(expertise: Legion::Data::Model::Apollo::Expertise).where(agent_id: agent_id).order(:domain).all.map(&:values)
            { success: true, agent_id: agent_id, entries: entries, count: entries.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.agent_profile', agent_id: agent_id)
            { success: false, error: e.message, agent_id: agent_id, entries: [], count: 0 }
          end

          def aggregate(**)
            return expertise_deferred(processed: 0) if Legion::Settings[:client][:shutting_down]

            unless expertise_models_ready?
              log.warn('Apollo Expertise.aggregate skipped: apollo_data_not_available')
              return { success: false, error: 'apollo_data_not_available' }
            end

            size = settings[:expertise][:aggregate_batch_size]
            raise ArgumentError, 'aggregate_batch_size must be a positive integer' unless size.is_a?(Integer) && size.positive?

            cap = settings[:expertise][:proficiency_cap]
            started = Time.now
            groups = expertise_groups
            log.debug("Apollo Expertise.aggregate groups=#{groups.size} batch_size=#{size}")

            agent_set = Set.new
            domain_set = Set.new
            processed = 0
            groups.each_slice(size) do |batch|
              return expertise_deferred(processed: processed) if Legion::Settings[:client][:shutting_down]
              return expertise_deferred(processed: processed) unless expertise_write_batch(groups: batch, cap: cap, started: started)

              agent_set.merge(batch.map { |group| group[:agent_id] })
              domain_set.merge(batch.map { |group| group[:domain] })
              processed += batch.size
            end

            { success: true, agents: agent_set.size, domains: domain_set.size }
              .tap { |result| log.info("Apollo Expertise.aggregate agents=#{result[:agents]} domains=#{result[:domains]}") }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.aggregate')
            { success: false, error: e.message }
          end

          private

          def expertise_groups(**)
            entries = Legion::Extensions::Apollo::Helpers::ExpertiseCoverage.evidence_pairs.select_append(:confidence).from_self
            entries.select_group(:agent_id, :domain)
                   .select_append { [count(1).as(:entry_count), avg(coalesce(confidence, 0.0)).as(:average_confidence)] }.naked.all
          end

          def expertise_deferred(processed:, **)
            log.info("Apollo Expertise.aggregate status=deferred reason=shutting_down processed=#{processed}")
            { success: false, deferred: true, reason: :shutting_down, processed: processed }
          end

          # Agent and domain have a nonunique composite index. Keep one
          # existing record per pair, including when historical duplicates exist.
          def expertise_write_batch(groups:, cap:, started:, **)
            model = Legion::Data::Model::Apollo::Expertise
            keys = groups.map { |group| group.values_at(:agent_id, :domain) }
            existing = model.where(%i[agent_id domain] => keys).order(:id).naked.each_with_object({}) do |row, records|
              records[row.values_at(:agent_id, :domain)] ||= row
            end
            return false if Legion::Settings[:client][:shutting_down]

            counts = {}
            scores = {}
            additions = []
            groups.each do |group|
              count = group[:entry_count]
              score = [group[:average_confidence].to_f * Math.log2(count + 1), cap].min
              row = existing[group.values_at(:agent_id, :domain)]
              if row
                counts[row[:id]] = count if count != row[:entry_count]
                scores[row[:id]] = score if score != row[:proficiency]
              else
                additions << [group[:agent_id], group[:domain], count, score]
              end
            end

            # Refresh activity as before, without resetting counts written by
            # newer ingestion or issuing a transaction for each group.
            unless existing.empty?
              updates = existing.values.map do |row|
                fields = { id: row[:id] }
                fields[:entry_count] = counts[row[:id]] if counts.key?(row[:id])
                fields[:proficiency] = scores[row[:id]] if scores.key?(row[:id])
                fields
              end
              model.update_batch(rows: updates, started: started, at: started)
            end
            unless additions.empty?
              rows = additions.map do |agent_id, domain, count, score|
                { agent_id: agent_id, domain: domain, entry_count: count, proficiency: score }
              end
              model.insert_missing(rows: rows, at: started)
            end
            true
          end
        end
      end
    end
  end
end
