# frozen_string_literal: true

require 'sequel'
require 'legion/data'
require 'legion/extensions/apollo/settings'

module Legion
  module Extensions
    module Apollo
      module Helpers
        # Apollo's shared-entry policy. These legacy wire markers identify
        # records that must stay local, even after an earlier promotion to global.
        module EntryVisibility
          PRIVATE_CONTEXT_KEYS = %w[gaia:system_prompt gaia:partner_model gaia:advisory].freeze
          PRIVATE_PREFIXES = %w[partner: owner: gaia:].freeze
          PRIVATE_TAGS = %w[selfknowledge gaialifecycle gaiacalibration gaiastate gaiaprivate
                            responseattribution bondevidence partner partnerinteraction
                            partnermodel partnerprofile partnerpreference].freeze
          PRIVATE_TAG_PAIRS = {
            'bond'         => %w[attachment calibration communicationpattern relationshiparc gaia].freeze,
            'theoryofmind' => %w[agentmodel].freeze,
            'socialgraph'  => %w[reputation].freeze,
            'trust'        => %w[trustentry].freeze
          }.freeze

          private

          # A request can contain multiple content blocks, matches or metadata
          # layers. Reject it if we cannot finish checking every layer.
          def entry_restricted?(payload:, **)
            # Sinatra and Transport have their own settings methods. Use Apollo's
            # native settings helper consistently across all incoming envelopes.
            depth = Legion::Extensions::Apollo.settings[:visibility][:max_envelope_depth]
            unless depth.is_a?(Integer) && depth.between?(1, Legion::Extensions::Apollo::MAX_ENVELOPE_DEPTH)
              raise ArgumentError, 'invalid visibility max_envelope_depth'
            end

            entry_layer_restricted?(payload: payload, remaining: depth)
          end

          def entry_layer_restricted?(payload:, remaining:, **)
            children = case payload
                       when Hash
                         return true if entry_marked_private?(payload: payload)

                         payload.each_value
                       when Array then payload
                       when ::Data then [payload.to_h]
                       else return false
                       end
            return true unless remaining.positive?

            children.any? { |child| entry_layer_restricted?(payload: child, remaining: remaining - 1) }
          end

          def entry_marked_private?(payload:, **)
            return true if payload.values_at(:gaia_private, 'gaia_private', :incognito, 'incognito').include?(true)
            return true if payload.keys.any? { |key| Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_CONTEXT_KEYS.include?(key.to_s) }
            return true if entry_local_source?(payload: payload)

            entry_private_tags?(tags: Array(payload[:tags]) + Array(payload['tags']))
          end

          def entry_local_source?(payload:, **)
            scopes = [payload[:access_scope], payload['access_scope']].compact.map { |scope| scope.to_s.strip.downcase }
            return true if scopes.include?('local')
            return false unless scopes.intersect?(%w[private team])

            [payload[:source_channel], payload['source_channel']].any? { |source| source.to_s.strip.downcase == 'gaia' }
          end

          def entry_private_tags?(tags:, **)
            keys = Array(tags).map { |tag| tag.to_s.scrub('').downcase.gsub(/[^a-z0-9:]/, '') }
            return true if keys.intersect?(Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_TAGS)

            prefixes = Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_PREFIXES
            return true if keys.any? { |tag| tag.start_with?(*prefixes) || tag.match?(/\A[ai]:?[0-9a-f]{62}\z/) }

            Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_TAG_PAIRS.any? do |name, values|
              keys.include?(name) && keys.intersect?(values)
            end
          end

          def entry_rejection(**)
            { success: false, error: 'private_gaia_state' }
          end

          def entry_visibility(requesting_principal_id: nil, **)
            shared = Sequel.lit(shared_entry_sql(adapter: Legion::Data::Model::Apollo::Entry.db.database_type))
            return shared unless requesting_principal_id

            Sequel.&(shared, entry_access_scope(requesting_principal_id: requesting_principal_id))
          end

          # Apply before ranking or limiting. Historical rows remain available
          # to the writer for content deduplication and revision history.
          def current_entry(**)
            proc do
              (is_latest =~ true) & (forget_reason =~ nil) & (status !~ 'archived') &
                ((expires_at =~ nil) | (expires_at > Sequel::CURRENT_TIMESTAMP))
            end
          end

          # Previous clients could promote local records as global. Filter each
          # candidate before ranking, graph expansion, export or re-embedding.
          # The only interpolated values are fixed schema names and tag constants.
          def shared_entry_sql(adapter:, **)
            source = case adapter
                     when :postgres then 'unnest(tags) AS markers(value)'
                     when :sqlite then "json_each(CASE WHEN json_valid(tags) THEN tags ELSE '[]' END) AS markers"
                     else raise ArgumentError, 'unsupported Apollo adapter'
                     end
            key = "lower(replace(replace(replace(trim(markers.value), '-', ''), '_', ''), ' ', ''))"
            prefixes = Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_PREFIXES.map do |prefix_value|
              "#{key} LIKE '#{prefix_value}%'"
            end
            groups = Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_TAG_PAIRS.map do |name, values|
              "(#{key} = '#{name}' AND EXISTS (SELECT 1 FROM #{source} WHERE #{key} IN ('#{values.join("','")}')))"
            end
            <<~SQL
              (lower(trim(coalesce(access_scope, 'global'))) <> 'local'
               AND NOT (lower(trim(coalesce(source_channel, ''))) = 'gaia'
                        AND lower(trim(coalesce(access_scope, 'global'))) IN ('private', 'team'))
               AND #{shared_context_sql(adapter: adapter)}
               AND NOT EXISTS (
                 SELECT 1 FROM #{source}
                 WHERE #{key} IN ('#{Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_TAGS.join("','")}')
                    OR #{prefixes.join(' OR ')}
                    OR #{entry_identity_sql(adapter: adapter, key: key)}
                    OR #{groups.join(' OR ')}
               ))
            SQL
          end

          # An older client may already have persisted a private marker in
          # source_context. Reject the record before ranking, even if global.
          def shared_context_sql(adapter:, **)
            keys = Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_CONTEXT_KEYS
            if adapter == :postgres
              markers = keys.map { |key| %($.**."#{key}") }
              markers.push('$.**.gaia_private ? (@ == true)', '$.**.incognito ? (@ == true)')
              tests = markers.map { |path| "jsonb_path_exists(source_context, '#{path}')" }
              return "(source_context IS NULL OR NOT (#{tests.join(' OR ')}))"
            end

            <<~SQL
              (source_context IS NULL OR
               (json_valid(source_context) AND NOT EXISTS (
                 SELECT 1 FROM json_tree(source_context) context_node
                 WHERE context_node.key IN ('#{keys.join("','")}')
                    OR (context_node.key IN ('gaia_private', 'incognito') AND context_node.type = 'true')
               )))
            SQL
          end

          # Legacy shared-store normalization stripped the colon from digest tags.
          def entry_identity_sql(adapter:, key:, **)
            return "#{key} ~ '^[ai]:?[0-9a-f]{62}$'" if adapter == :postgres

            <<~SQL
              (((length(#{key}) = 64 AND substr(#{key}, 1, 2) IN ('a:', 'i:'))
                OR (length(#{key}) = 63 AND substr(#{key}, 1, 1) IN ('a', 'i')))
               AND substr(#{key}, -62) NOT GLOB '*[^0-9a-f]*')
            SQL
          end

          def entry_access_scope(requesting_principal_id:, **)
            return { access_scope: 'global' } if requesting_principal_id.zero?

            # Aliases and team membership require their own optional identity
            # models. A missing provider must never broaden access.
            scopes = [{ access_scope: 'global' }, { access_scope: 'private', identity_principal_id: requesting_principal_id }]
            if defined?(Legion::Data::Model::Identity::Identity)
              identities = Legion::Data::Model::Identity::Identity.where(principal_id: requesting_principal_id, active: true).select(:id)
              scopes << { access_scope: 'private', identity_principal_id: nil, identity_id: identities }
            end
            if defined?(Legion::Data::Model::Identity::GroupMembership)
              current = Legion::Data::Model::Identity::GroupMembership.where(status: 'active')
                                                                      .where(Sequel.|({ expires_at: nil }, Sequel[:expires_at] > Sequel::CURRENT_TIMESTAMP))
              groups = current.where(principal_id: requesting_principal_id).select(:group_id)
              scopes << { access_scope: 'team', identity_principal_id: current.where(group_id: groups).select(:principal_id) }
            end
            Sequel.|(*scopes)
          end
        end
      end
    end
  end
end
