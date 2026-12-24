# frozen_string_literal: true

require 'legion/settings'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Apollo
      extend Legion::Settings::Helper

      # These ceilings are part of the disclosure and scan contracts.
      MAX_REFERENCES = 16
      MAX_REFERENCE_RESULTS = 3
      MAX_ENVELOPE_DEPTH = 100
      MAX_WRITEBACK_TAGS = 5
      MAX_CORROBORATION_CANDIDATES = 100
      MAX_CORROBORATION_EVIDENCE = 500

      def self.default_settings(**)
        {
          visibility:          { max_envelope_depth: MAX_ENVELOPE_DEPTH },
          reference_evidence:  {
            max_references:   MAX_REFERENCES,
            max_results:      MAX_REFERENCE_RESULTS,
            rarity_smoothing: 1.0
          },
          confidence:          {
            initial:                  0.5,
            corroboration_boost:      0.3,
            retrieval_boost:          0.02,
            write_gate:               0.6,
            novelty_gate:             0.3,
            corroboration_similarity: 0.9
          },
          power_law_alpha:     0.05,
          decay_threshold:     0.05,
          stale_days:          90,
          decay_min_age_hours: 168,
          graph:               {
            spread_factor:  0.6,
            default_depth:  2,
            min_activation: 0.1
          },
          ingest:              { max_tags: 5 },
          query:               {
            semantic_statuses:           [:confirmed],
            retrieval_statuses:          %i[confirmed candidate],
            min_semantic_chars:          3,
            tag_match:                   :any,
            default_limit:               10,
            default_min_confidence:      0.3,
            retrieval_limit:             5,
            redistribute_min_confidence: 0.5,
            mesh_export_min_confidence:  0.5,
            mesh_export_limit:           100
          }
        }.merge(maintenance_defaults, service_defaults)
      end

      def self.maintenance_defaults
        {
          gas:           {
            enabled:                  false,
            relate_confidence_gate:   0.7,
            synthesis_confidence_cap: 0.7,
            min_synthesis_facts:      2,
            similar_entries_limit:    3,
            fallback_confidence:      0.5
          },
          maintenance:   {
            force_decay_factor: 0.5,
            decay_page_size:    500,
            reembed_limit:      100
          },
          contradiction: {
            enabled:              false,
            similar_limit:        10,
            min_confidence:       0.0,
            similarity_threshold: 0.7,
            relation_weight:      0.8,
            max_content_chars:    4000
          },
          corroboration: {
            relation_weight:      1.0,
            scan_limit:           50,
            candidate_limit:      MAX_CORROBORATION_CANDIDATES,
            evidence_limit:       MAX_CORROBORATION_EVIDENCE,
            same_provider_weight: 0.5
          },
          expertise:     {
            aggregate_batch_size:      250,
            departure_domain_limit:    8192,
            initial_proficiency:       0.0,
            min_agents_at_risk:        2,
            critical_domain_threshold: 3,
            proficiency_cap:           1.0
          }
        }
      end
      private_class_method :maintenance_defaults

      def self.service_defaults
        {
          entity_extractor: {
            min_confidence: 0.7,
            types:          %w[person service repository concept]
          },
          entity_watchdog:  {
            enabled:               false,
            concept_keywords:      [],
            types:                 %w[person service repository concept],
            detect_confidence:     0.5,
            exists_min_confidence: 0.1,
            min_confidence:        0.7,
            dedup_threshold:       0.92,
            lookback_seconds:      300,
            log_limit:             50,
            history_batches:       4,
            min_history_entries:   100
          },
          domain_isolation: {
            claims_optimization: ['claims_optimization'],
            clinical_care:       %w[clinical_care general],
            general:             :all
          },
          data:             {
            apollo_write: false
          },
          writeback:        {
            enabled:            true,
            min_content_length: 50,
            max_content_length: 4000,
            min_tag_length:     3,
            max_tags:           MAX_WRITEBACK_TAGS
          },
          actors:           {
            decay_interval:           3600,
            expertise_interval:       1800,
            corroboration_interval:   900,
            contradiction_interval:   600,
            entity_watchdog_interval: 120
          }
        }
      end
      private_class_method :service_defaults
    end
  end
end

# Standalone clients and reference matching can load before extension discovery.
Legion::Settings.get.load_module_settings(extensions: { apollo: Legion::Extensions::Apollo.default_settings })
