# frozen_string_literal: true

require 'sequel'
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
            policy = Legion::Extensions::Apollo.policy(section: :visibility)
            entry_layer_restricted?(payload: payload, remaining: policy[:max_envelope_depth])
          end

          def entry_layer_restricted?(payload:, remaining:, **)
            children = case payload
                       when Hash
                         return true if entry_marked_private?(payload: payload)

                         payload.each_value
                       when Array then payload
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

          def visible_entries(dataset:, requesting_principal_id: nil, **)
            sql = entry_visibility_sql(adapter: dataset.db.database_type, requesting_principal_id: requesting_principal_id)
            return dataset.where(Sequel.lit(sql)) unless requesting_principal_id

            dataset.where(Sequel.lit(sql, requesting_principal_id: requesting_principal_id))
          end

          def entry_visibility_sql(adapter:, qualified: false, requesting_principal_id: nil, **)
            criteria = [shared_entry_sql(adapter: adapter, qualified: qualified)]
            criteria << entry_access_scope_sql(qualified: qualified, global_only: requesting_principal_id.zero?) if requesting_principal_id
            criteria.join(' AND ')
          end

          # Previous clients could promote local records as global. Filter each
          # candidate before ranking, graph expansion, export or re-embedding.
          # The only interpolated values are fixed schema names and tag constants.
          def shared_entry_sql(adapter:, qualified: false, **)
            prefix = qualified ? 'e.' : ''
            field = "#{prefix}tags"
            source = case adapter
                     when :postgres then "unnest(#{field}) AS markers(value)"
                     when :sqlite then "json_each(CASE WHEN json_valid(#{field}) THEN #{field} ELSE '[]' END) AS markers"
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
              (lower(trim(coalesce(#{prefix}access_scope, 'global'))) <> 'local'
               AND NOT (lower(trim(coalesce(#{prefix}source_channel, ''))) = 'gaia'
                        AND lower(trim(coalesce(#{prefix}access_scope, 'global'))) IN ('private', 'team'))
               AND NOT EXISTS (
                 SELECT 1 FROM #{source}
                 WHERE #{key} IN ('#{Legion::Extensions::Apollo::Helpers::EntryVisibility::PRIVATE_TAGS.join("','")}')
                    OR #{prefixes.join(' OR ')}
                    OR #{entry_identity_sql(adapter: adapter, key: key)}
                    OR #{groups.join(' OR ')}
               ))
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

          def entry_access_scope_sql(qualified: false, global_only: false, **)
            prefix = qualified ? 'e.' : ''
            return "#{prefix}access_scope = 'global'" if global_only

            <<~SQL
              (#{prefix}access_scope = 'global'
               OR (#{prefix}access_scope = 'private'
                   AND (#{prefix}identity_principal_id = :requesting_principal_id
                        OR #{prefix}identity_id IN (SELECT id FROM identities WHERE principal_id = :requesting_principal_id)))
               OR (#{prefix}access_scope = 'team'
                   AND EXISTS (
                     SELECT 1 FROM identity_group_memberships igm1
                     JOIN identity_group_memberships igm2 ON igm1.group_id = igm2.group_id
                     WHERE igm1.principal_id = :requesting_principal_id
                       AND igm2.principal_id = #{prefix}identity_principal_id
                   )))
            SQL
          end
        end
      end
    end
  end
end
