# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/runners/gas'

RSpec.describe Legion::Extensions::Apollo::Runners::Gas, 'synthesis phase' do
  it 'requires enough independent facts before starting synthesis' do
    facts = [{ content: 'one' }, { content: 'two' }, { content: 'three' }]
    allow(Legion::LLM).to receive(:started?).and_return(true)
    expect(described_class).to receive(:gas_llm_synthesize).once.with(facts).and_return([{ content: 'combined' }])
    Legion::Settings.with_overlay(extensions: { apollo: { gas: { min_synthesis_facts: 3 } } }) do
      expect(described_class.send(:gas_phase_synthesize, facts.first(2), [])).to be_empty
      expect(described_class.send(:gas_phase_synthesize, facts, [])).to eq([{ content: 'combined' }])
    end
    Legion::Settings.with_overlay(extensions: { apollo: { gas: { min_synthesis_facts: 1 } } }) do
      expect { described_class.send(:gas_phase_synthesize, facts, []) }.to raise_error(ArgumentError, /min_synthesis_facts/)
    end
  end

  it 'does not synthesize or deposit a mechanical observation' do
    allow(Legion::LLM).to receive(:started?).and_return(false)
    allow(described_class).to receive(:settings).and_return(
      Legion::Extensions::Apollo.default_settings.merge(gas: Legion::Extensions::Apollo.default_settings[:gas].merge(enabled: true))
    )
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:handle_ingest)

    result = described_class.process(
      request_id: 'req-synthesize', messages: [{ content: 'question' }], response_content: 'observation',
      access_scope: 'private', identity_principal_id: 42, content_sanitized: true
    )

    expect(result).to include(success: true, phases_completed: 0, reason: 'llm_unavailable')
  end
end
