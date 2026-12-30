# frozen_string_literal: true

require 'legion/data'
require 'legion/extensions/apollo/client'
require 'legion/extensions/apollo/helpers/entry_visibility'
require 'legion/extensions/apollo/helpers/expertise_coverage'

module Legion
  module Extensions
    module Apollo
      module GaiaIntegration
        extend Legion::Data::Helper
        extend Legion::Extensions::Apollo::Helpers::EntryVisibility

        class << self
          def publish_insight(insight:, agent_id:, **)
            return unless publishable?(insight: insight)

            client = Legion::Extensions::Apollo::Client.new(agent_id: agent_id)
            client.store_knowledge(
              content:      insight[:content],
              content_type: :observation,
              source_agent: agent_id,
              tags:         Array(insight[:tags])
            )
          end

          def publishable?(insight:, **)
            return false if entry_restricted?(payload: insight)
            return false unless insight.slice(:access_scope, 'access_scope').values.all? { |scope| scope.to_s == 'global' }

            confidence = (insight[:confidence] || 0).to_f
            novelty = insight[:novelty] ? insight[:novelty].to_f : (1.0 - confidence)
            thresholds = Legion::Extensions::Apollo.settings[:confidence]
            %i[write_gate novelty_gate].each do |key|
              value = thresholds[key]
              raise ArgumentError, "invalid confidence #{key}" unless value.is_a?(Numeric) && value.real? && value.finite? && value.between?(0, 1)
            end
            confidence > thresholds[:write_gate] && novelty > thresholds[:novelty_gate]
          end

          def handle_mesh_departure(agent_id:, **)
            return unless data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry) && defined?(Legion::Data::Model::Apollo::Expertise)

            sole_expert_domains = Legion::Extensions::Apollo::Helpers::ExpertiseCoverage.sole_domains(
              expertise: Legion::Data::Model::Apollo::Expertise, agent_id: agent_id
            ).select_map(:domain)

            return nil if sole_expert_domains.empty?

            threshold = Legion::Extensions::Apollo.settings[:expertise][:critical_domain_threshold]
            raise ArgumentError, 'invalid expertise critical_domain_threshold' unless threshold.is_a?(Integer) && !threshold.negative?

            {
              event:           'knowledge_vulnerability',
              agent_id:        agent_id,
              domains_at_risk: sole_expert_domains,
              severity:        sole_expert_domains.size > threshold ? :critical : :warning
            }
          end
        end
      end
    end
  end
end
