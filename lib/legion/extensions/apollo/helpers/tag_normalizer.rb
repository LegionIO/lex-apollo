# frozen_string_literal: true

require 'legion/extensions/apollo/settings'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module TagNormalizer
          include Legion::Settings::Helper

          ALIASES = {
            'c#' => 'csharp', '.net' => 'dotnet', 'c++' => 'cplusplus',
            'node.js' => 'nodejs', 'vue.js' => 'vuejs', 'react.js' => 'reactjs'
          }.freeze

          private

          def tag_normalize(raw:, **)
            tag = raw.to_s.strip.downcase
            tag = ALIASES[tag] if ALIASES.key?(tag)
            tag = tag.gsub(/[^a-z0-9\- ]/, '')
                     .gsub(/\s+/, '-').squeeze('-')
                     .sub(/^-/, '')
                     .sub(/-$/, '')
            tag.empty? ? nil : tag
          end

          def tag_normalize_all(tags:, max: settings[:ingest][:max_tags], **)
            Array(tags)
              .filter_map { |tag| tag_normalize(raw: tag) }
              .uniq
              .first(max)
          end
        end
      end
    end
  end
end
