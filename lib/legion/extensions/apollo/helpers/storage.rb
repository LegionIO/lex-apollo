# frozen_string_literal: true

require 'sequel'
require 'legion/data'
require 'sequel/extensions/pg_array'
require 'sequel/extensions/pg_json'
require 'legion/json'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module Storage
          private

          def storage_serialize_tags(tags:, **)
            case Legion::Data::Model::Apollo::Entry.db.database_type
            when :postgres then Sequel.pg_array(Array(tags).map(&:to_s), :text)
            when :sqlite then Legion::JSON.dump(Array(tags).map(&:to_s))
            else raise ArgumentError, 'unsupported Apollo adapter'
            end
          end

          def storage_serialize_embedding(vector:, **)
            return nil if vector.nil?

            case Legion::Data::Model::Apollo::Entry.db.database_type
            when :postgres then "[#{vector.join(',')}]"
            when :sqlite then Legion::JSON.dump(vector)
            else raise ArgumentError, 'unsupported Apollo adapter'
            end
          end

          def storage_serialize_provenance(provenance:, **)
            return nil if provenance.nil?

            case Legion::Data::Model::Apollo::Entry.db.database_type
            when :postgres then Sequel.pg_jsonb(provenance)
            when :sqlite then Legion::JSON.dump(provenance)
            else raise ArgumentError, 'unsupported Apollo adapter'
            end
          end

          def storage_deserialize_tags(tags:, **)
            return [] if tags.nil? || tags == '{}'
            return tags.to_a if tags.is_a?(Array) || tags.is_a?(Sequel::Postgres::PGArray)

            parsed = Legion::JSON.load(tags)
            raise ArgumentError, 'stored Apollo tags must be an array' unless parsed.is_a?(Array)

            parsed
          end

          def storage_tag_filter(tags:, tag_match: :any, **)
            values = storage_serialize_tags(tags: tags)
            if Legion::Data::Model::Apollo::Entry.db.database_type == :postgres
              operator = tag_match.to_s == 'all' ? '@>' : '&&'
              return Sequel.lit("tags #{operator} CAST(? AS text[])", values)
            end

            predicate = if tag_match.to_s == 'all'
                          'NOT EXISTS (SELECT 1 FROM json_each(?) wanted WHERE NOT EXISTS ' \
                            '(SELECT 1 FROM json_each(tags) stored WHERE stored.value = wanted.value))'
                        else
                          'EXISTS (SELECT 1 FROM json_each(tags) stored ' \
                            'WHERE stored.value IN (SELECT value FROM json_each(?)))'
                        end
            Sequel.lit(predicate, values)
          end
        end
      end
    end
  end
end
