# frozen_string_literal: true

module Legion
  module Extensions
    module Apollo
      module GaiaIntegration
        MAX_REFERENCES = 16
        MAX_EVIDENCE = 3

        class << self
          # Only local, operator-approved documents can contribute passages.
          # Never send the search terms, evidence or a fallback query to a service.
          def reference_evidence(scope:, references:, cues:,
                                 limit: Legion::Extensions::Apollo::GaiaIntegration::MAX_EVIDENCE, **)
            # The service has no hard dependency on the optional lex-knowledge
            # matcher or the legion-apollo local document provider.
            return [] unless defined?(Legion::Extensions::Knowledge::Helpers::LocalReference)
            return [] unless defined?(Legion::Apollo::Local::Reference)
            return [] unless references.is_a?(Array) && references.size.between?(1, Legion::Extensions::Apollo::GaiaIntegration::MAX_REFERENCES)
            return [] unless limit.is_a?(Integer) && limit.positive?

            candidates = references.flat_map do |reference|
              Legion::Extensions::Knowledge::Helpers::LocalReference.matches(scope: scope, reference: reference, cues: cues)
            end
            return [] if candidates.empty?

            rank_evidence(candidates: candidates.uniq { |entry| entry[:id] },
                          limit:      [limit, Legion::Extensions::Apollo::GaiaIntegration::MAX_EVIDENCE].min)
          end

          private

          # Weight literal cues by inverse document frequency. Repeating a
          # paragraph within one document contributes no independent votes.
          def rank_evidence(candidates:, limit:)
            documents = candidates.group_by { |entry| entry[:document_id] }.values
            hits = documents.flat_map { |rows| rows.flat_map { |row| row[:matched_cues] }.uniq }.tally
            weights = hits.transform_values { |count| 1.0 + Math.log((documents.size + 1.0) / (count + 1)) }
            total = weights.values.sum
            return [] unless total.positive?

            scored = candidates.map do |entry|
              weight = entry[:matched_cues].sum { |cue| weights.fetch(cue) }
              entry.merge(score: (weight / total).round(6), gaia_private: true)
            end
            scored.sort_by { |row| [-row[:score], row[:document_id], row[:line], row[:offset]] }.first(limit)
          end
        end
      end
    end
  end
end
