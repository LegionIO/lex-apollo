# frozen_string_literal: true

require 'sequel'

module Legion
  module Extensions
    module Apollo
      module Helpers
        # The service runs independently of legion-apollo. Enforce the local
        # client's reserved tag families again at the broker and SQL boundaries.
        module GaiaState
          # A cloned parser or database error retains its payload and causes.
          # Build fresh diagnostics from the class name and the trusted rescue site.
          class PrivateError < StandardError
            def initialize(error_class:, **)
              super("Apollo operation failed (#{error_class})")
              frame = caller_locations(1, 1).first
              set_backtrace(["#{File.basename(frame.path)}:#{frame.lineno}:in '#{frame.base_label}'"])
            end
          end

          MAX_ENVELOPE_DEPTH = 100
          RESERVED = %w[selfknowledge gaialifecycle gaiacalibration gaiastate gaiaprivate
                        responseattribution bondevidence partner partnerinteraction
                        partnermodel partnerprofile partnerpreference].freeze
          GROUPS = {
            'bond'         => %w[attachment calibration communicationpattern relationshiparc gaia].freeze,
            'theoryofmind' => %w[agentmodel].freeze,
            'socialgraph'  => %w[reputation].freeze,
            'trust'        => %w[trustentry].freeze
          }.freeze

          private

          def gaia_state?(payload:, **)
            gaia_private_layer?(value: payload, remaining: Legion::Extensions::Apollo::Helpers::GaiaState::MAX_ENVELOPE_DEPTH)
          end

          # Evidence can arrive inside matches, content blocks or nested metadata.
          # Fail closed when a cyclic or deeply nested value cannot be fully checked.
          def gaia_private_layer?(value:, remaining:)
            children = case value
                       when Hash
                         return true if gaia_marked?(payload: value)

                         value.each_value
                       when Array then value
                       else return false
                       end
            return true unless remaining.positive?

            children.any? { |child| gaia_private_layer?(value: child, remaining: remaining - 1) }
          end

          def gaia_marked?(payload:, **)
            return true if payload.values_at(:gaia_private, 'gaia_private', :incognito, 'incognito').include?(true)
            return true if gaia_private_origin?(payload: payload)

            gaia_reserved_tags?(tags: Array(payload[:tags]) + Array(payload['tags']))
          end

          def gaia_private_origin?(payload:, **)
            scopes = [payload[:access_scope], payload['access_scope']].compact.map { |scope| scope.to_s.strip.downcase }
            return true if scopes.include?('local')
            return false unless scopes.intersect?(%w[private team])

            [payload[:source_channel], payload['source_channel']].any? { |source| source.to_s.strip.downcase == 'gaia' }
          end

          def gaia_reserved_tags?(tags:, **)
            keys = Array(tags).map { |tag| tag.to_s.scrub('').downcase.gsub(/[^a-z0-9:]/, '') }
            return true if keys.intersect?(Legion::Extensions::Apollo::Helpers::GaiaState::RESERVED)
            return true if keys.any? { |tag| tag.start_with?('partner:', 'owner:', 'gaia:') || tag.match?(/\A[ai]:?[0-9a-f]{62}\z/) }

            Legion::Extensions::Apollo::Helpers::GaiaState::GROUPS.any? do |name, values|
              keys.include?(name) && keys.intersect?(values)
            end
          end

          def gaia_rejection(**)
            { success: false, error: 'private_gaia_state' }
          end

          def gaia_visible_rows(dataset:, **)
            dataset.where(Sequel.lit(gaia_visible_sql(adapter: dataset.db.database_type)))
          end

          # Previous clients could promote local records as global. Filter each
          # candidate before ranking, graph expansion, export or re-embedding.
          # The only interpolated values are fixed schema names and tag constants.
          def gaia_visible_sql(adapter:, qualified: false, **)
            prefix = qualified ? 'e.' : ''
            field = "#{prefix}tags"
            source = case adapter
                     when :postgres then "unnest(#{field}) AS markers(value)"
                     when :sqlite then "json_each(CASE WHEN json_valid(#{field}) THEN #{field} ELSE '[]' END) AS markers"
                     else raise ArgumentError, 'unsupported Apollo adapter'
                     end
            key = "lower(replace(replace(replace(trim(markers.value), '-', ''), '_', ''), ' ', ''))"
            groups = Legion::Extensions::Apollo::Helpers::GaiaState::GROUPS.map do |name, values|
              "(#{key} = '#{name}' AND EXISTS (SELECT 1 FROM #{source} WHERE #{key} IN ('#{values.join("','")}')))"
            end
            <<~SQL
              (lower(trim(coalesce(#{prefix}access_scope, 'global'))) <> 'local'
               AND NOT (lower(trim(coalesce(#{prefix}source_channel, ''))) = 'gaia'
                        AND lower(trim(coalesce(#{prefix}access_scope, 'global'))) IN ('private', 'team'))
               AND NOT EXISTS (
                 SELECT 1 FROM #{source}
                 WHERE #{key} IN ('#{Legion::Extensions::Apollo::Helpers::GaiaState::RESERVED.join("','")}')
                    OR #{key} LIKE 'partner:%'
                    OR #{key} LIKE 'owner:%'
                    OR #{key} LIKE 'gaia:%'
                    OR #{gaia_identity_sql(adapter: adapter, key: key)}
                    OR #{groups.join(' OR ')}
               ))
            SQL
          end

          # Legacy shared-store normalization stripped the colon from digest tags.
          def gaia_identity_sql(adapter:, key:, **)
            return "#{key} ~ '^[ai]:?[0-9a-f]{62}$'" if adapter == :postgres

            <<~SQL
              (((length(#{key}) = 64 AND substr(#{key}, 1, 2) IN ('a:', 'i:'))
                OR (length(#{key}) = 63 AND substr(#{key}, 1, 1) IN ('a', 'i')))
               AND substr(#{key}, -62) NOT GLOB '*[^0-9a-f]*')
            SQL
          end
        end
      end
    end
  end
end
