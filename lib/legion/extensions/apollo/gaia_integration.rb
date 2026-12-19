# frozen_string_literal: true

require 'legion/extensions/apollo/client'
require 'legion/extensions/apollo/helpers/data_models'
require 'legion/extensions/apollo/helpers/entry_visibility'

module Legion
  module Extensions
    module Apollo
      module GaiaIntegration
        extend Legion::Extensions::Apollo::Helpers::DataModels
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
            thresholds = Legion::Extensions::Apollo.policy(section: :confidence)
            confidence > thresholds[:write_gate] && novelty > thresholds[:novelty_gate]
          end

          def handle_mesh_departure(agent_id:)
            return nil if data_model_expertise.nil?

            sole_expert_domains = data_model_expertise
                                  .where(agent_id: agent_id)
                                  .all
                                  .select { |e| sole_expert?(e.domain, agent_id) }
                                  .map(&:domain)

            return nil if sole_expert_domains.empty?

            threshold = Legion::Extensions::Apollo.policy(section: :expertise)[:critical_domain_threshold]
            {
              event:           'knowledge_vulnerability',
              agent_id:        agent_id,
              domains_at_risk: sole_expert_domains,
              severity:        sole_expert_domains.size > threshold ? :critical : :warning
            }
          end

          private

          def sole_expert?(domain, agent_id)
            return false if data_model_expertise.nil?

            count = data_model_expertise
                    .where(domain: domain)
                    .exclude(agent_id: agent_id)
                    .count
            count.zero?
          end
        end
      end
    end
  end
end
