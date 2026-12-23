# frozen_string_literal: true

require 'digest/sha2'
require 'legion/extensions/apollo/settings'

module Legion
  module Extensions
    module Apollo
      module Helpers
        # The host owns reference approval and supplies its scoped matcher.
        # Apollo only ranks the returned passages, entirely in memory.
        module ReferenceEvidence
          extend Legion::Settings::Helper

          class << self
            # Match an approved topic to one complete domain without sending
            # the human's wording to the service database.
            def topic_digest(topic:, **)
              return unless topic.is_a?(String) && topic.valid_encoding? && (topic.encoding == Encoding::UTF_8 || topic.ascii_only?)

              value = topic.encode(Encoding::UTF_8).unicode_normalize(:nfkc).downcase(:fold).gsub(/[[:space:]]+/, ' ').strip
              Digest::SHA256.hexdigest(value) unless value.empty?
            end

            def reference_evidence(scope:, references:, cues:, limit: Legion::Extensions::Apollo::MAX_REFERENCE_RESULTS, **)
              return [] unless block_given?
              raise ArgumentError, 'reference_evidence must be an object' unless settings[:reference_evidence].is_a?(Hash)

              max_references = settings[:reference_evidence][:max_references]
              max_results = settings[:reference_evidence][:max_results]
              smoothing = settings[:reference_evidence][:rarity_smoothing]
              validate_reference_limits(max_references: max_references, max_results: max_results, smoothing: smoothing)

              return [] unless limit.is_a?(Integer) && limit.positive?
              return [] unless references.is_a?(Array) && references.size.between?(1, max_references)

              candidates = references.flat_map do |reference|
                yield(scope: scope, reference: reference, cues: cues)
              end
              return [] if candidates.empty?

              rank_evidence(candidates: candidates.uniq { |entry| entry[:id] },
                            limit:      [limit, max_results].min,
                            smoothing:  smoothing.to_f)
            end

            private

            def validate_reference_limits(max_references:, max_results:, smoothing:, **)
              unless max_references.is_a?(Integer) && max_references.between?(1, Legion::Extensions::Apollo::MAX_REFERENCES)
                raise ArgumentError, 'invalid reference_evidence max_references'
              end
              unless max_results.is_a?(Integer) && max_results.between?(1, Legion::Extensions::Apollo::MAX_REFERENCE_RESULTS)
                raise ArgumentError, 'invalid reference_evidence max_results'
              end
              return if smoothing.is_a?(Numeric) && smoothing.real? && smoothing.to_f.finite? && smoothing.to_f.positive?

              raise ArgumentError, 'invalid reference_evidence rarity_smoothing'
            end

            # Weight literal cues by inverse document frequency. Repeating a
            # paragraph within one document contributes no independent votes.
            def rank_evidence(candidates:, limit:, smoothing:, **)
              documents = candidates.group_by { |entry| entry[:document_id] }.values
              hits = documents.flat_map { |rows| rows.flat_map { |row| row[:matched_cues] }.uniq }.tally
              weights = hits.transform_values { |count| 1.0 + Math.log((documents.size + smoothing) / (count + smoothing)) }
              total = weights.values.sum
              return [] unless total.positive?

              scored = candidates.map do |entry|
                weight = entry[:matched_cues].uniq.sum { |cue| weights.fetch(cue) }
                entry.merge(score: (weight / total).round(6), gaia_private: true)
              end
              scored.sort_by { |row| [-row[:score], row[:document_id], row[:line], row[:offset]] }.first(limit)
            end
          end
        end
      end
    end
  end
end
