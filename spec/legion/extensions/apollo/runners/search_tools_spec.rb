# frozen_string_literal: true

require 'spec_helper'
require 'json_schemer'

RSpec.describe 'Apollo search tool contracts' do
  invalid_limits = ['2', 0, -1, 1.5, nil, true].freeze
  valid_limits = [2, 2.0].freeze
  [
    [Legion::Extensions::Apollo::Runners::Knowledge, :query, %i[query_knowledge handle_query retrieve_relevant]],
    [Legion::Extensions::Apollo::Runners::Request, :text, %i[query retrieve]]
  ].each do |runner, field, functions|
    functions.each do |function|
      context "#{runner}.#{function}" do
        let(:definition) { runner.definition_for(function) }
        let(:schema) { JSONSchemer.schema(definition.fetch(:inputs)) }
        let(:arguments) { { field => 'timer' } }

        it 'declares a local operation with the correct input and no schema default for limit' do
          expect(definition).to include(remote_invocable: false)
          expect(definition[:desc]).not_to be_empty
          expect(definition[:inputs][:required]).to eq(function == :retrieve_relevant ? [] : [field.to_s])
          expect(definition[:inputs][:properties][:limit]).to include(type: 'integer', minimum: 1)
          expect(definition[:inputs][:properties][:limit]).not_to have_key(:default)
          expect(schema.valid?(arguments)).to be(true)
          expect(schema.valid?(arguments.merge(unrecognized: true))).to be(false)
        end

        it 'accepts typed confidence, tags and status filters and rejects invalid values' do
          input = arguments.merge(limit: 2, min_confidence: 0.6, tags: %w[timer], status: %w[confirmed], tag_match: 'all')
          expect(schema.valid?(input)).to be(true)
          expect(schema.valid?(input.merge(tags: 'timer', status: 'confirmed'))).to be(true)
          expect(schema.valid?(input.merge(min_confidence: '0.6'))).to be(false)
          expect(schema.valid?(input.merge(tags: [1]))).to be(false)
          expect(schema.valid?(input.merge(status: false))).to be(false)
          expect(schema.valid?(input.merge(tag_match: 'other'))).to be(false)
          expect(schema.valid?(input.merge(skip: true))).to eq(function == :retrieve_relevant)
        end

        it 'rejects strings, zero, negative and fractional limits in the actual JSON schema' do
          invalid_limits.each do |limit|
            errors = schema.validate(arguments.merge(limit: limit)).to_a
            expect(errors).to include(hash_including('data_pointer' => '/limit'))
          end
        end

        it 'delivers integer-valued limits and typed filters to semantic search' do
          entry = double('entry', db: :test)
          [runner, Legion::Extensions::Apollo::Runners::Knowledge].uniq.each do |mod|
            allow(mod).to receive(:data_model_entry).and_return(entry)
          end
          allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:data_model_access_log).and_return(:available)
          allow(Legion::Extensions::Apollo::Runners::Embedding).to receive(:generate).and_return(vector: [1.0], provenance: {})
          filters = { min_confidence: 0.6, tags: ['timer'], tag_match: 'all' }
          expected = filters.merge(limit: an_instance_of(Integer).and(eq(2)))
          expect(Legion::Extensions::Apollo::Runners::Search).to receive(:semantic_search)
            .with(hash_including(expected)).twice.and_return(entries: [])
          valid_limits.each do |limit|
            input = arguments.merge(filters, limit: limit)
            expect(schema.valid?(input)).to be(true)
            expect(runner.public_send(function, **input)).to include(success: true)
          end
        end
      end
    end
  end
end
