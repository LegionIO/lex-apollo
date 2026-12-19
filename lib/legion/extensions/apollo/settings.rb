# frozen_string_literal: true

require 'legion/settings'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Apollo
      extend Legion::Settings::Helper

      # Standalone callers can arrive before the host has built the extension.
      # Merge only the requested section, without changing the shared settings.
      def self.policy(section:, configured: settings, **)
        overrides = configured.fetch(section, {})
        raise ArgumentError, "extensions.apollo.#{section} must be an object" unless overrides.is_a?(Hash)

        defaults = default_settings.fetch(section)
        values = defaults.merge(overrides)
        validate_policy(section: section, values: values, defaults: defaults)
        values
      end

      def self.validate_policy(section:, values:, defaults:, **)
        case section
        when :reference_evidence
          validate_budgets(values: values, ceilings: defaults.slice(:max_references, :max_results))
          validate_smoothing(value: values[:rarity_smoothing])
        when :visibility
          validate_budgets(values: values, ceilings: defaults)
        when :writeback
          validate_budgets(values: values, ceilings: defaults.slice(:max_tags))
          %i[min_tag_length min_content_length max_content_length].each do |key|
            raise ArgumentError, "invalid writeback #{key}" unless values[key].is_a?(Integer) && values[key].positive?
          end
        when :corroboration
          validate_budgets(values: values, ceilings: defaults.slice(:candidate_limit, :evidence_limit))
        when :expertise
          threshold = values[:critical_domain_threshold]
          raise ArgumentError, 'invalid expertise critical_domain_threshold' unless threshold.is_a?(Integer) && !threshold.negative?
        when :confidence
          validate_gates(values: values.slice(:write_gate, :novelty_gate))
        end
      end
      private_class_method :validate_policy

      def self.validate_gates(values:, **)
        values.each do |key, value|
          raise ArgumentError, "invalid confidence #{key}" unless value.is_a?(Numeric) && value.real? && value.finite? && value.between?(0, 1)
        end
      end
      private_class_method :validate_gates

      def self.validate_smoothing(value:, **)
        return if value.is_a?(Numeric) && value.real? && value.to_f.finite? && value.to_f.positive?

        raise ArgumentError, 'extensions.apollo.reference_evidence.rarity_smoothing must be finite and positive'
      end
      private_class_method :validate_smoothing

      # The default disclosure and scan budgets are also their hard ceilings.
      def self.validate_budgets(values:, ceilings:, **)
        ceilings.each do |key, maximum|
          raise ArgumentError, "#{key} must be an integer from 1 to #{maximum}" unless values[key].is_a?(Integer) && values[key].between?(1, maximum)
        end
      end
      private_class_method :validate_budgets

      def self.default_settings(**)
        {
          visibility:          { max_envelope_depth: 100 },
          reference_evidence:  {
            max_references:   16,
            max_results:      3,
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
          query:               {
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
            similar_entries_limit:    3,
            fallback_confidence:      0.5
          },
          maintenance:   {
            force_decay_factor: 0.5,
            reembed_limit:      100
          },
          contradiction: {
            enabled:              false,
            similar_limit:        10,
            similarity_threshold: 0.7,
            relation_weight:      0.8,
            max_content_chars:    4000
          },
          corroboration: {
            relation_weight:      1.0,
            scan_limit:           50,
            candidate_limit:      100,
            evidence_limit:       500,
            same_provider_weight: 0.5
          },
          expertise:     {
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
            log_limit:             50
          },
          domain_isolation: {
            'claims_optimization' => ['claims_optimization'],
            'clinical_care'       => %w[clinical_care general],
            'general'             => :all
          },
          data:             {
            apollo_write: false
          },
          writeback:        {
            enabled:            true,
            min_content_length: 50,
            max_content_length: 4000,
            min_tag_length:     3,
            max_tags:           5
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
