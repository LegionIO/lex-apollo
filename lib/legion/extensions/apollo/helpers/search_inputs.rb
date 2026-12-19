# frozen_string_literal: true

module Legion
  module Extensions
    module Apollo
      module Helpers
        # Keep the optional limit out of the schema defaults. The runner selects
        # the configured query or retrieval limit when it receives the call.
        module SearchInputs
          # JSON Schema accepts 2.0 as an integer. Ruby and Sequel need an
          # Integer. Never truncate a fraction or coerce a string.
          def self.normalize_limit(value:, **)
            return value unless value.is_a?(Float) && value.finite? && value.positive? && value == value.to_i

            value.to_i
          end

          def self.schema(field:, required: true, **extra)
            strings = { type: 'array', items: { type: 'string' } }
            values = { anyOf: [strings, { type: 'string' }] }
            properties = {
              field => { type: 'string', description: 'Text to search for in Apollo.' },
              limit: { type: 'integer', minimum: 1, description: 'Maximum results as a positive integer. Omit for the configured default.' },
              min_confidence: { type: 'number', minimum: 0, maximum: 1 },
              tags: values, status: values,
              tag_match: { type: 'string', enum: %w[any all] },
              exclude_source_agents: strings,
              domain: { type: 'string' }
            }
            { type: 'object', properties: properties.merge(extra), required: required ? [field.to_s] : [], additionalProperties: false }
          end
        end
      end
    end
  end
end
