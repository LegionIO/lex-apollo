# frozen_string_literal: true

require 'legion/transport'
require 'legion/extensions/apollo/transport/exchanges/apollo'
require 'legion/extensions/apollo/helpers/entry_visibility'

module Legion
  module Extensions
    module Apollo
      module Transport
        module Messages
          class Ingest < Legion::Transport::Message
            include Legion::Extensions::Apollo::Helpers::EntryVisibility

            def exchange
              Legion::Extensions::Apollo::Transport::Exchanges::Apollo
            end

            def routing_key
              'legion.apollo.ingest'
            end

            def message(**)
              raise ArgumentError, 'private_gaia_state' if entry_restricted?(payload: @options)

              { context: {} }.merge(
                @options.slice(:content, :content_type, :tags, :source_agent, :source_provider,
                               :source_channel, :knowledge_domain, :submitted_by, :submitted_from,
                               :content_hash, :context, :access_scope, :identity_principal_id,
                               :identity_id, :identity_canonical_name, :embedding, :embedding_provenance,
                               :source_model, :model, :provider, :instance, :dimensions, :reply_to, :correlation_id)
              )
            end

            def publish_envelope_options(options:, **)
              super(options: options.except(:content_type))
            end

            def type
              'apollo_ingest'
            end

            def validate
              raise TypeError, 'content is required' unless @options[:content].is_a?(String)

              @valid = true
            end
          end
        end
      end
    end
  end
end
