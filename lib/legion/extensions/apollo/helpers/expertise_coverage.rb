# frozen_string_literal: true

require 'legion/data'
require 'legion/extensions/apollo/helpers/entry_visibility'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module ExpertiseCoverage
          include Legion::Extensions::Apollo::Helpers::EntryVisibility
          extend self

          def current_entries(**)
            Legion::Data::Model::Apollo::Entry.where(&current_entry)
                                              .where(status: 'confirmed', access_scope: 'global', is_inference: false)
                                              .where(entry_visibility(requesting_principal_id: 0)).exclude(source_agent: nil)
          end

          def evidence_pairs(**)
            entries = current_entries
            case entries.db.database_type
            when :postgres
              entries.select { [source_agent.as(:agent_id), coalesce(knowledge_domain, tags.sql_subscript(1), 'general').as(:domain)] }
            when :sqlite
              entries.select { [source_agent.as(:agent_id), coalesce(knowledge_domain, json_extract(tags, '$[0]'), 'general').as(:domain)] }
            else raise ArgumentError, 'unsupported Apollo adapter'
            end
          end

          def current_expertise(expertise:, **)
            raise Sequel::Error, 'apollo_data_connection_mismatch' unless expertise.db.equal?(Legion::Data::Model::Apollo::Entry.db)

            expertise.where(%i[agent_id domain] => evidence_pairs)
          end

          # Report exact stored domains only. Normalized-equivalent names do
          # not establish the absence of another owner outside this lookup.
          def sole_domains(expertise:, agent_id:, **)
            eligible = current_expertise(expertise: expertise).exclude(domain: nil)
            owned = eligible.where(agent_id: agent_id).select(:domain)
            eligible.where(domain: owned).select_group(:domain)
                    .having { |row| row.count(row.agent_id).distinct =~ 1 }.order(:domain)
          end

          private

          def expertise_models_ready?(**)
            data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry) && defined?(Legion::Data::Model::Apollo::Expertise)
          end
        end
      end
    end
  end
end
