# frozen_string_literal: true

require 'legion/data'
require 'legion/extensions/apollo/helpers/entry_visibility'
require 'legion/extensions/apollo/helpers/reference_evidence'

module Legion
  module Extensions
    module Apollo
      module Helpers
        # The authorized local job supplies a membership reader. A broadcast
        # cannot provide that reader or establish a departure by itself.
        module ExpertiseCoverage
          include Legion::Data::Helper
          include Legion::Extensions::Apollo::Helpers::EntryVisibility

          # A domain can have several rows for the same agent. Count distinct
          # owners across all its records before limiting the result.
          def self.sole_domains(expertise:, agent_id:, **)
            owned = expertise.where(agent_id: agent_id).exclude(domain: nil).select(:domain)
            agents = Sequel.function(:count, :agent_id).distinct
            expertise.where(domain: owned).select_group(:domain).having(agents => 1).order(:domain)
          end

          def departure_risk(transition:, requester:, capability:, topic_digest:, **)
            return unless block_given? && valid_transition?(transition: transition, requester: requester, capability: capability)
            return unless valid_digest?(value: topic_digest)

            source = departure_source
            return unless source && transition == yield(requester: requester, capability: capability)
            return unless sole_public_match?(agent_id: transition[:agent_id], topic_digest: topic_digest, limit: source[:limit])
            return unless transition == yield(requester: requester, capability: capability) && source == departure_source

            log.debug { 'action=departure_risk status=confirmed next_action=verify_alternative' }
            { transition_id: transition.fetch(:transition_id), action: :verify_alternative }
          end

          private

          # Data loads the service model classes only when the respective
          # tables exist. A local SQLite client alone cannot read expertise.
          def expertise_models_ready?(**)
            data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry) && defined?(Legion::Data::Model::Apollo::Expertise)
          end

          def departure_source(**)
            return unless expertise_models_ready?

            config = settings
            return if config[:enabled] == false || config[:expertise].nil?

            limit = config[:expertise][:departure_domain_limit]
            raise ArgumentError, 'departure_domain_limit must be a positive integer' unless limit.is_a?(Integer) && limit.positive?

            database = data_connection
            return unless database.equal?(Legion::Data::Model::Apollo::Entry.db) && database.equal?(Legion::Data::Model::Apollo::Expertise.db)

            { database: database, limit: limit }
          end

          def valid_transition?(transition:, requester:, capability:, **)
            return false unless transition.is_a?(Hash) && transition.size == 7 && transition[:version] == 1
            return false unless transition[:generation].is_a?(Integer) && transition[:generation].positive?
            return false unless %w[expired unregistered].include?(transition[:reason]) && valid_digest?(value: transition[:transition_id])
            return false unless transition[:capability] == capability && ![transition[:agent_id], transition[:node]].include?(requester)

            [requester, capability, transition[:agent_id], transition[:node]].all? do |value|
              value.is_a?(String) && value.valid_encoding? && !value.empty? && value == value.strip
            end
          end

          def valid_digest?(value:, **)
            value.is_a?(String) && value.ascii_only? && value.match?(/\A[0-9a-f]{64}\z/)
          end

          def sole_public_match?(agent_id:, topic_digest:, limit:, **)
            entries = Legion::Data::Model::Apollo::Entry
            public_domains = entries.where(source_agent: agent_id, access_scope: 'global', status: 'confirmed',
                                           is_latest: true, is_inference: false, forget_reason: nil)
                                    .where(Sequel.|({ expires_at: nil }, Sequel[:expires_at] > Sequel::CURRENT_TIMESTAMP))
                                    .where(Sequel.lit(shared_entry_sql(adapter: entries.db.database_type)))
                                    .select(:knowledge_domain)
            sole = Legion::Extensions::Apollo::Helpers::ExpertiseCoverage.sole_domains(
              expertise: Legion::Data::Model::Apollo::Expertise, agent_id: agent_id
            )
            # Database collations can treat equivalent Unicode spellings as
            # different domains. Compare alternative owners locally using the
            # same normalization as the approved topic. Never return their names.
            covered = sole.where(domain: public_domains).unordered.select_append(Sequel.as(1, :sole))
            others = Legion::Data::Model::Apollo::Expertise.exclude(agent_id: agent_id).exclude(domain: nil)
                                                           .select(:domain, Sequel.as(0, :sole)).distinct
            domains = covered.union(others, all: true).limit(limit + 1).naked.all
            if domains.size > limit
              log.debug { 'action=departure_risk status=abstained reason=domain_limit' }
              return false
            end

            matching = domains.select do |record|
              Legion::Extensions::Apollo::Helpers::ReferenceEvidence.topic_digest(topic: record[:domain]) == topic_digest
            end
            matching.any? && matching.all? { |record| record[:sole] == 1 }
          rescue Sequel::Error => e
            handle_exception(e, level: :warn, operation: :apollo_departure_risk)
            false
          end
        end
      end
    end
  end
end
