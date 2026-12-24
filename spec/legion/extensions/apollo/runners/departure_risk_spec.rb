# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/apollo/gaia_integration'
require 'legion/extensions/apollo/helpers/reference_evidence'
require 'legion/extensions/apollo/runners/expertise'

RSpec.describe Legion::Extensions::Apollo::Runners::Expertise, '.departure_risk' do
  let(:database) { Sequel.sqlite }
  let(:entry_model) { Class.new(Sequel::Model(database)) { set_dataset :apollo_entries } }
  let(:expertise_model) { Class.new(Sequel::Model(database)) { set_dataset :apollo_expertise } }
  let(:matcher) { Legion::Extensions::Apollo::Helpers::ReferenceEvidence }
  let(:transition) do
    { version: 1, generation: 3, agent_id: 'peer', node: 'elsewhere', reason: 'expired',
      capability: 'checklist', transition_id: '1' * 64 }.freeze
  end
  let(:request) do
    { requester: 'local', capability: 'checklist', transition: transition, topic_digest: matcher.topic_digest(topic: 'RÉSEAU') }
  end
  let(:selector) do
    lambda do |requester:, capability:|
      transition if requester == 'local' && capability == 'checklist'
    end
  end
  let(:expected) { { transition_id: transition[:transition_id], action: :verify_alternative } }

  before do
    database.create_table(:apollo_expertise) do
      primary_key :id
      String :agent_id
      String :domain
    end
    database.create_table(:apollo_entries) do
      primary_key :id
      %i[source_agent knowledge_domain access_scope tags source_channel source_context status forget_reason].each { |field| String field }
      TrueClass :is_latest, default: true
      TrueClass :is_inference, default: false
      DateTime :expires_at
    end
    stub_const('Legion::Data::Model::Apollo::Entry', entry_model)
    stub_const('Legion::Data::Model::Apollo::Expertise', expertise_model)
    allow(described_class).to receive(:data_connected?).and_return(true)
    allow(described_class).to receive(:data_connection).and_return(database)
    allow(Legion::Extensions::Apollo::GaiaIntegration).to receive(:data_connected?).and_return(true)
    expertise_model.create(agent_id: 'peer', domain: 'réseau')
  end

  after { database.disconnect }

  def provision(**fields)
    entry_model.create({ source_agent: 'peer', knowledge_domain: 'réseau', status: 'confirmed',
                         access_scope: 'global', tags: '[]', source_channel: 'corpus', source_context: '{}' }.merge(fields))
  end

  def watch_queries(**)
    queries = []
    logger = Object.new
    logger.define_singleton_method(:info) { |sql| queries << sql }
    database.loggers << logger
    queries
  end

  it 'requires an exact approved topic and returns only an alternative check and its revision' do
    provision
    queries = watch_queries
    expect(described_class.departure_risk(**request, &selector)).to eq(expected)
    expect(queries.size).to eq(1)
    expect(queries.first).not_to include('RÉSEAU', 'réseau', request[:topic_digest], transition[:transition_id])
    expect(matcher.topic_digest(topic: " re\u0301seau ")).to eq(request[:topic_digest])
    expect(described_class.departure_risk(**request, topic_digest: matcher.topic_digest(topic: 'réseau privé'), &selector)).to be_nil
    expect(described_class.departure_risk(**request, &selector)).to eq(expected)
    expertise_model.create(agent_id: 'another', domain: 'réseau')
    expect(described_class.departure_risk(**request, &selector)).to be_nil
  end

  it 'does not expose the local check through runner or route discovery' do
    expect(described_class.public_instance_methods(false)).not_to include(:departure_risk)
    expect(described_class.methods(false)).not_to include(:departure_risk)
    expect(described_class.departure_risk(**request)).to be_nil
  end

  it 'withholds a sole-expert claim when a different provider uses equivalent Unicode or spacing' do
    subject = 'CAÑAS   del Oboe'
    expertise_model.create(agent_id: 'peer', domain: subject)
    provision(knowledge_domain: subject)
    check = request.merge(topic_digest: matcher.topic_digest(topic: 'cañas del oboe'))
    expect(described_class.departure_risk(**check, &selector)).to eq(expected)

    expertise_model.create(agent_id: 'other', domain: "can\u0303as del oboe")
    expect(described_class.departure_risk(**check, &selector)).to be_nil
  end

  it 'rejects unapproved, mismatched or partial transitions before consulting the database' do
    provision
    queries = watch_queries
    expect(described_class.departure_risk(**request, requester: 'other', &selector)).to be_nil
    expect(described_class.departure_risk(**request, capability: 'draft', &selector)).to be_nil
    expect(described_class.departure_risk(**request, transition: transition.merge(generation: 2), &selector)).to be_nil
    [nil, {}, transition.merge(version: 2), transition.merge(generation: 0), transition.merge(transition_id: 'bad'),
     transition.merge(reason: 'silent'), transition.merge(agent_id: 'local'), transition.merge(node: ''),
     transition.merge(capability: 'draft'), transition.merge(raw_text: 'untrusted')].each do |value|
      expect(described_class.departure_risk(**request, transition: value) { value }).to be_nil
    end
    allow(described_class).to receive(:data_connected?).and_return(false)
    expect(described_class.departure_risk(**request, &selector)).to be_nil
    expect(queries).to be_empty
  end

  it 'rechecks live membership after the database read and ignores a rejoin or newer departure' do
    provision
    [nil, transition.merge(transition_id: '2' * 64, generation: 4)].each do |replacement|
      states = [transition, replacement]
      expect(described_class.departure_risk(**request) { states.shift }).to be_nil
      expect(states).to be_empty
    end
  end

  it 'requires an enabled, configured Apollo store on the same connection at both checks' do
    provision
    settings = { enabled: false, expertise: { departure_domain_limit: 3 } }
    allow(described_class).to receive(:settings).and_return({}, settings)
    expect(described_class.departure_risk(**request, &selector)).to be_nil
    expect(described_class.departure_risk(**request, &selector)).to be_nil
    settings[:enabled] = true
    checks = 0
    result = described_class.departure_risk(**request) do
      checks += 1
      settings[:enabled] = false if checks == 2
      transition
    end
    expect(result).to be_nil
    expect(checks).to eq(2)
    settings[:enabled] = true
    allow(described_class).to receive(:data_connection).and_return(database, Object.new)
    expect(described_class.departure_risk(**request, &selector)).to be_nil
  end

  it 'requires current confirmed global evidence from that peer, excluding private and generated sources' do
    [{ access_scope: 'private' }, { access_scope: 'team' }, { source_agent: 'another' }, { status: 'candidate' },
     { is_latest: false }, { is_inference: true }, { expires_at: Time.utc(2000) }, { forget_reason: 'expired' },
     { tags: '["partner:someone"]' }, { source_context: '{"gaia_private":true}' }, { knowledge_domain: 'other' }].each { |row| provision(**row) }
    expect(described_class.departure_risk(**request, &selector)).to be_nil
  end

  it 'abstains on excess or unavailable evidence and leaves programming failures visible' do
    provision
    expertise_model.create(agent_id: 'peer', domain: 'second')
    provision(knowledge_domain: 'second')
    allow(described_class).to receive(:settings).and_return(expertise: { departure_domain_limit: 1 })
    expect(described_class.departure_risk(**request, &selector)).to be_nil
    allow(described_class).to receive(:settings).and_return(expertise: { departure_domain_limit: 0 })
    expect { described_class.departure_risk(**request, &selector) }.to raise_error(ArgumentError, /departure_domain_limit/)
    allow(described_class).to receive(:settings).and_call_original
    error = Sequel::PoolTimeout.new('offline')
    allow(expertise_model).to receive(:where).and_raise(error)
    expect(described_class).to receive(:handle_exception).with(error, level: :warn, operation: :apollo_departure_risk)
    expect(described_class.departure_risk(**request, &selector)).to be_nil
    allow(expertise_model).to receive(:where).and_raise(NoMethodError)
    expect { described_class.departure_risk(**request, &selector) }.to raise_error(NoMethodError)
  end

  it 'preserves the departure report and selects distinct sole domains with one query' do
    12.times { |i| expertise_model.create(agent_id: 'peer', domain: "work-#{i}") }
    expertise_model.create(agent_id: 'peer', domain: 'réseau')
    expertise_model.create(agent_id: 'other', domain: 'work-9')
    queries = watch_queries
    result = Legion::Extensions::Apollo::GaiaIntegration.handle_mesh_departure(agent_id: 'peer')
    expect(result).to include(agent_id: 'peer', severity: :critical, event: 'knowledge_vulnerability')
    expect(result[:domains_at_risk]).to include('réseau')
    expect(result[:domains_at_risk]).not_to include('work-9')
    expect(result[:domains_at_risk].length).to eq(12)
    expect(queries.size).to eq(1)
  end
end
