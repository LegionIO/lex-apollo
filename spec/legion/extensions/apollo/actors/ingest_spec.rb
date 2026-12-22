# frozen_string_literal: true

require 'spec_helper'

require 'legion/extensions/apollo/actors/ingest'
require 'legion/extensions/apollo/actors/writeback_store'
require 'legion/extensions/apollo/actors/writeback_vectorize'

[Legion::Extensions::Apollo::Actor::Ingest, Legion::Extensions::Apollo::Actor::WritebackStore].each do |actor_class|
  RSpec.describe actor_class do
    subject(:actor) { described_class.new }

    let(:payload) { { content: 'remote fact', content_type: 'fact' } }

    it 'uses explicit null ownership for an unidentified producer rather than the service process identity' do
      allow_any_instance_of(described_class.superclass).to receive(:process_message).and_return(payload)

      expect(actor.process_message('payload', nil, nil)).to eq(
        **payload, identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil
      )
    end

    it 'preserves producer identity and explicit null identity fields after superclass decoding' do
      identity = { identity_principal_id: 31, identity_id: nil, identity_canonical_name: 'producer@example.test' }
      allow_any_instance_of(described_class.superclass).to receive(:process_message).and_return(payload.merge(identity))

      expect(actor.process_message('payload', nil, nil)).to include(identity)
    end
  end
end

[Legion::Extensions::Apollo::Actor::WritebackStore, Legion::Extensions::Apollo::Actor::WritebackVectorize].each do |actor_class|
  RSpec.describe actor_class do
    it 'does not prepare or activate a disabled consumer' do
      actor = described_class.allocate
      allow(Legion::LLM).to receive(:started?).and_return(false)
      expect(actor).not_to receive(:create_dedicated_channel)
      expect(actor).not_to receive(:subscribe)
      expect(actor.prepare).to be_nil
      expect(actor.activate).to be_nil
    end
  end
end
