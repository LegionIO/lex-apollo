# frozen_string_literal: true

require 'digest'
require 'socket'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/apollo/helpers/capability'
require 'legion/extensions/apollo/helpers/entry_visibility'
require 'legion/extensions/apollo/helpers/tag_normalizer'
require 'legion/extensions/apollo/runners/writeback'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module Writeback
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Apollo::Helpers::Capability
          include Legion::Extensions::Apollo::Helpers::EntryVisibility
          include Legion::Extensions::Apollo::Helpers::TagNormalizer
          extend self

          RESEARCH_TOOLS = %w[read_file search_files search_content run_command].freeze

          def evaluate_and_route(request:, response:, enrichments: {}, **)
            return { success: true, skipped: true, reason: :disabled } unless settings[:writeback][:enabled] == true

            metadata = request.metadata
            if entry_restricted?(payload: [metadata, request.messages, response.message, enrichments])
              return { success: true, skipped: true, reason: :private_gaia_state }
            end
            return { success: true, skipped: true, reason: :not_research } unless writeback_should_capture?(response: response, enrichments: enrichments)

            payload = writeback_build_payload(request: request, response: response, metadata: metadata)
            writeback_route_payload(payload: payload)
          end

          def content_hash(content:, **)
            normalized = content.to_s.strip.downcase.gsub(/\s+/, ' ')
            Digest::MD5.hexdigest(normalized)
          end

          private

          def writeback_should_capture?(response:, enrichments:, **)
            minimum = settings[:writeback][:min_content_length]
            raise ArgumentError, 'invalid writeback min_content_length' unless minimum.is_a?(Integer) && minimum.positive?

            content = writeback_response_content(response: response)
            return false if content.nil? || content.length < minimum

            writeback_tool_names(response: response, enrichments: enrichments).intersect?(RESEARCH_TOOLS)
          end

          def writeback_build_payload(request:, response:, metadata: request.metadata, source_channel: nil, **)
            maximum = settings[:writeback][:max_content_length]
            raise ArgumentError, 'invalid writeback max_content_length' unless maximum.is_a?(Integer) && maximum.positive?

            content = writeback_response_content(response: response)[0...maximum]
            caller_identity = writeback_extract_identity(request: request)
            user_query = writeback_extract_user_query(request: request)
            message = response.message
            model = message[:model] || (response.model if response.respond_to?(:model))
            provider = message[:provider] || (response.provider if response.respond_to?(:provider))
            metadata = {} unless metadata.is_a?(Hash)
            producer = metadata.slice(:context, :access_scope, :identity_principal_id, :identity_id, :identity_canonical_name,
                                      :source_agent, :source_provider, :source_model, :source_channel, :knowledge_domain)

            {
              content:               content,
              content_type:          'observation',
              tags:                  writeback_derive_tags(query: user_query),
              source_agent:          model || 'unknown',
              source_model:          model,
              source_provider:       provider,
              context:               {},
              identity_principal_id: nil,
              source_channel:        "#{source_channel || 'pipeline'}_synthesis",
              submitted_by:          caller_identity,
              submitted_from:        Socket.gethostname,
              knowledge_domain:      nil,
              content_hash:          content_hash(content: content)
            }.merge(producer)
          end

          def writeback_route_payload(payload:, **)
            if capability_can_embed?
              Legion::Extensions::Apollo::Runners::Writeback.handle_vectorize(**payload)
            else
              Legion::Extensions::Apollo::Runners::Writeback.writeback_deliver(payload: payload, has_embedding: false)
            end
          end

          def writeback_response_content(response:, **)
            msg = response.message
            return nil unless msg.is_a?(Hash)

            msg[:content] || msg['content']
          end

          def writeback_extract_identity(request:, **)
            return 'unknown' unless request.caller.is_a?(Hash)

            request.caller.dig(:requested_by, :identity) || 'unknown'
          end

          def writeback_extract_user_query(request:, **)
            message = request.messages.reverse_each.find do |entry|
              role = entry.is_a?(Hash) ? entry[:role] || entry['role'] : entry.role
              role.to_s == 'user'
            end
            return '' unless message
            return message.text unless message.is_a?(Hash)

            message[:content] || message['content']
          end

          def writeback_tool_names(response:, enrichments:, **)
            # Inference::Response exposes tools. Older research callers supply
            # tool_calls or attach tool history to their enrichment map.
            calls = []
            calls.concat(Array(response.tools)) if response.respond_to?(:tools)
            calls.concat(Array(response.tool_calls)) if response.respond_to?(:tool_calls)
            calls.concat(Array(enrichments[:tool_calls] || enrichments['tool_calls']))
            calls.map { |call| call.is_a?(Hash) ? call[:name] || call['name'] : call.name }
          end

          def writeback_derive_tags(query:, **)
            maximum = settings[:writeback][:max_tags]
            minimum = settings[:writeback][:min_tag_length]
            unless maximum.is_a?(Integer) && maximum.between?(1, Legion::Extensions::Apollo::MAX_WRITEBACK_TAGS)
              raise ArgumentError, 'invalid writeback max_tags'
            end
            raise ArgumentError, 'invalid writeback min_tag_length' unless minimum.is_a?(Integer) && minimum.positive?

            stop_words = %w[a an the is are was were be been being have has had do does did will would shall
                            should may might can could of in to for on with at by from as into about between
                            how what when where why who which this that these those it its and or but not]
            words = query.to_s.downcase.gsub(/[^a-z0-9\s]/, '').split
                         .reject { |word| stop_words.include?(word) || word.length < minimum }
            tag_normalize_all(tags: words, max: maximum)
          end
        end
      end
    end
  end
end
