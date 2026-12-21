# frozen_string_literal: true

require 'legion/data'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Apollo
      module Runners
        module Expertise
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          extend self

          def get_expertise(domain:, min_proficiency: settings[:expertise][:initial_proficiency], **)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Expertise)

            entries = Legion::Data::Model::Apollo::Expertise.where(domain: domain).where { proficiency >= min_proficiency }.order(Sequel.desc(:proficiency)).all
            formatted = entries.map(&:values)
            { success: true, domain: domain, min_proficiency: min_proficiency, entries: formatted, count: formatted.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.get_expertise', domain: domain)
            { success: false, error: e.message, entries: [], count: 0 }
          end

          def domains_at_risk(min_agents: settings[:expertise][:min_agents_at_risk], **)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Expertise)

            agent_count = Sequel.function(:count, :agent_id).distinct
            domains = Legion::Data::Model::Apollo::Expertise.select_group(:domain).select_append(agent_count.as(:agent_count))
                                                            .having(agent_count < min_agents).order(:domain).naked.all
            { success: true, min_agents: min_agents, domains: domains, count: domains.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.domains_at_risk')
            { success: false, error: e.message, domains: [], count: 0 }
          end

          def agent_profile(agent_id:, **)
            return { success: false, error: 'apollo_data_not_available' } unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Expertise)

            entries = Legion::Data::Model::Apollo::Expertise.where(agent_id: agent_id).order(:domain).all.map(&:values)
            { success: true, agent_id: agent_id, entries: entries, count: entries.size }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.agent_profile', agent_id: agent_id)
            { success: false, error: e.message, agent_id: agent_id, entries: [], count: 0 }
          end

          def aggregate(**)
            unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry) && defined?(Legion::Data::Model::Apollo::Expertise)
              log.warn('Apollo Expertise.aggregate skipped: apollo_data_not_available')
              return { success: false, error: 'apollo_data_not_available' }
            end

            groups = expertise_groups
            log.debug("Apollo Expertise.aggregate groups=#{groups.size}")

            agent_set = Set.new
            domain_set = Set.new
            groups.each do |group|
              expertise_write_group(group: group)
              agent_set << group[:agent_id]
              domain_set << group[:domain]
            end

            { success: true, agents: agent_set.size, domains: domain_set.size }
              .tap { |result| log.info("Apollo Expertise.aggregate agents=#{result[:agents]} domains=#{result[:domains]}") }
          rescue Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.expertise.aggregate')
            { success: false, error: e.message }
          end

          private

          def expertise_groups(**)
            domain = case Legion::Data::Model::Apollo::Entry.db.database_type
                     when :postgres then Sequel.lit("COALESCE(knowledge_domain, tags[1], 'general')")
                     when :sqlite then Sequel.lit("COALESCE(knowledge_domain, json_extract(tags, '$[0]'), 'general')")
                     else raise ArgumentError, "unsupported Apollo adapter: #{Legion::Data::Model::Apollo::Entry.db.database_type}"
                     end

            Legion::Data::Model::Apollo::Entry.exclude(source_agent: nil)
                                              .select(Sequel[:source_agent].as(:agent_id), domain.as(:domain),
                                                      Sequel.function(:count, Sequel.lit('*')).as(:entry_count),
                                                      Sequel.function(:avg, Sequel.function(:coalesce, :confidence, 0.0)).as(:average_confidence))
                                              .group(:source_agent, domain).naked.all
          end

          def expertise_write_group(group:, **)
            count = group[:entry_count]
            proficiency = expertise_proficiency(average_confidence: group[:average_confidence], entry_count: count)
            existing = Legion::Data::Model::Apollo::Expertise.first(agent_id: group[:agent_id], domain: group[:domain])

            if existing
              existing.update(proficiency: proficiency, entry_count: count, last_active_at: Time.now)
            else
              Legion::Data::Model::Apollo::Expertise.create(agent_id: group[:agent_id], domain: group[:domain], proficiency: proficiency,
                                                            entry_count: count, last_active_at: Time.now)
            end
          end

          def expertise_proficiency(average_confidence:, entry_count:, **)
            cap = settings[:expertise][:proficiency_cap]
            [average_confidence.to_f * Math.log2(entry_count + 1), cap].min
          end
        end
      end
    end
  end
end
