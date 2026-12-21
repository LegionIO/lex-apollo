# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'legion/extensions/apollo/runners/query_response'

RSpec.describe Legion::Extensions::Apollo::Runners::QueryResponse, :apollo_database do
  let(:exchange) { double('default exchange', name: '') }
  let(:channel) do
    double('channel', default_exchange: exchange, using_publisher_confirmations?: false, confirm_select: true, wait_for_confirms: true)
  end
  let(:reply_queue) { double('reply queue', name: 'apollo-reply') }
  let(:replies) { [] }
  let(:entry) do
    { id: 'entry-1', content: 'A shared fact', content_type: 'fact', confidence: 0.8,
      tags: ['ruby'], source_agent: 'worker', depth: 0, activation: 1.0 }
  end

  before do
    hide_const('Legion::Identity::Process') if defined?(Legion::Identity::Process)
    allow(Legion::Transport::Connection).to receive(:channel).and_return(channel)
    allow(exchange).to receive(:channel).and_return(channel)
    allow(exchange).to receive(:on_return) { |&handler| @return_handler = handler }
    allow(exchange).to receive(:publish) do |payload, **properties|
      if properties[:routing_key].start_with?('missing-')
        info = Struct.new(:reply_code, :reply_text).new(312, 'NO_ROUTE')
        @return_handler.call(info, Struct.new(:headers).new(properties[:headers]), payload)
      else
        replies << { properties: properties, result: Legion::JSON.load(payload) }
      end
    end
  end

  it 'publishes the actual browse result with the AMQP correlation on the default exchange' do
    Legion::Data::Model::Apollo::Entry.insert(content: entry[:content], content_type: 'fact', tags: '["ruby"]', status: 'confirmed', confidence: 0.8)
    result = described_class.handle_request(query: '', reply_to: reply_queue.name, correlation_id: 'query-123')

    expect(result).to include(success: true, mode: :browse, entries: [include(id: 1, content: entry[:content])])
    expect(channel).to have_received(:confirm_select).once
    expect(replies.one?).to be true
    expect(replies.first[:properties]).to include(mandatory: true, message_id: a_kind_of(String))
    expect(replies.first[:result]).to eq(Legion::JSON.load(Legion::JSON.dump(result)))
    expect(replies.first[:properties]).to include(routing_key: 'apollo-reply', correlation_id: 'query-123', content_type: 'application/json')
  end

  it 'uses empty-query retrieval semantics instead of returning browse entries' do
    described_class.handle_request(action: 'retrieve', query: '', reply_to: reply_queue.name)

    expect(replies.first[:result]).to eq(success: true, entries: [], count: 0)
  end

  it 'executes traversal and publishes graph depth and activation' do
    expect(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:graph_traverse)
      .with(hash_including(entry_id: 'entry-1', requesting_principal_id: 0)).and_return([entry])
    described_class.handle_request(action: 'traverse', entry_id: 'entry-1', reply_to: reply_queue.name)

    expect(replies.first[:result]).to include(success: true, entries: [include(id: 'entry-1', depth: 0, activation: 1.0)])
  end

  it 'keeps requests without a reply destination fire-and-forget' do
    expect(exchange).not_to receive(:publish)

    expect(described_class.handle_request(action: 'retrieve', query: '')).to eq(success: true, entries: [], count: 0)
  end

  it 'publishes a structured error instead of dispatching an unsupported action' do
    described_class.handle_request(action: 'delete_all', query: '', reply_to: reply_queue.name)

    expect(replies.first[:result]).to eq(success: false, error: 'invalid_action')
  end

  it 'publishes a structured error when a query body is missing' do
    described_class.handle_request(action: 'query', reply_to: reply_queue.name)

    expect(replies.first[:result]).to include(success: false, error: 'invalid_request')
  end

  it 'rejects nonpositive and malformed traversal identities rather than executing a graph lookup' do
    expect(Legion::Extensions::Apollo::Runners::Knowledge).not_to receive(:graph_traverse)

    [0, -1, nil, '', [], {}, 1.5, true].each do |entry_id|
      result = described_class.handle_request(action: 'traverse', entry_id: entry_id, reply_to: reply_queue.name)

      expect(result).to include(success: false, error: :invalid_request)
      expect(replies.last[:result]).to include(success: false, error: 'invalid_request')
    end
  end

  context 'with native SQLite entry identities' do
    before do
      Legion::Data::Model::Apollo::Entry.insert(id: 1, content: 'SQLite root', content_type: 'fact',
                                                confidence: 0.8, tags: '[]', source_agent: 'worker',
                                                status: 'confirmed', access_scope: 'global')
    end

    it 'traverses a positive integer and preserves its native type in the reply' do
      result = described_class.handle_request(action: 'traverse', entry_id: 1, reply_to: reply_queue.name)

      expect(result).to include(success: true, entries: [include(id: 1, content: 'SQLite root', depth: 0, activation: 1.0)])
      expect(replies.first[:result]).to include(success: true, entries: [include(id: 1)])
    end

    it 'returns an empty successful graph for a valid identity that is not present' do
      described_class.handle_request(action: 'traverse', entry_id: 2, reply_to: reply_queue.name)

      expect(replies.first[:result]).to eq(success: true, entries: [], count: 0)
    end
  end

  it 'routes a correlated reply through real in-process transport with only the visible rows' do
    script = <<~'RUBY'
      require 'legion/extensions/apollo'
      require 'fixtures/apollo_database'
      Legion::Data::Model::Apollo::Entry.create(content: 'example', status: 'confirmed', tags: '[]', confidence: 0.9)
      Legion::Data::Model::Apollo::Entry.create(content: 'private', status: 'confirmed', tags: '["partner"]', confidence: 0.9)
      Legion::Transport::Connection.setup
      channel = Legion::Transport::Connection.session.create_channel
      queue = channel.queue_declare_without_recording_topology('apollo-reply-test')
      replies = []
      queue.subscribe(manual_ack: false) do |_delivery, properties, body|
        replies << { correlation_id: properties.correlation_id, response: Legion::JSON.load(body) }
      end
      Legion::Extensions::Apollo::Runners::QueryResponse.handle_request(
        query: '', reply_to: 'apollo-reply-test', correlation_id: 'wire-correlation', action: 'query'
      )
      Legion::Transport::Connection.shutdown
      puts "APOLLO_RESULT=#{Legion::JSON.dump(replies)}"
    RUBY
    stdout, stderr, status = Open3.capture3({ 'LEGION_MODE' => 'lite' }, RbConfig.ruby, '-Ilib', '-Ispec', '-e', script)
    expect(status).to be_success, stderr
    expect(ApolloSpecOutput.parse(stdout)).to contain_exactly(
      include(correlation_id: 'wire-correlation', response: include(success: true, count: 1, entries: [include(content: 'example')]))
    )
  end

  it 'raises when the broker cannot route the reply instead of acknowledging success' do
    expect do
      described_class.handle_request(action: 'retrieve', query: '', reply_to: "missing-#{SecureRandom.uuid}")
    end.to raise_error(IOError, /reply publication failed/)
  end

  it 'propagates publication exceptions to the subscription retry boundary' do
    allow(exchange).to receive(:publish).and_raise(IOError, 'connection lost')

    expect do
      described_class.handle_request(action: 'retrieve', query: '', reply_to: reply_queue.name)
    end.to raise_error(IOError, 'connection lost')
  end

  it 'raises on a negative publisher confirmation so the request can retry' do
    allow(channel).to receive(:wait_for_confirms).and_return(false)

    expect do
      described_class.handle_request(action: 'retrieve', query: '', reply_to: reply_queue.name)
    end.to raise_error(IOError, /reply publication failed/)
  end

  it 'retires an ambiguously timed-out channel before propagating the failure' do
    allow(channel).to receive(:wait_for_confirms).and_raise(Timeout::Error)
    allow(channel).to receive(:open?).and_return(true)
    expect(channel).to receive(:close)

    expect do
      described_class.handle_request(action: 'retrieve', query: '', reply_to: reply_queue.name)
    end.to raise_error(Timeout::Error)
  end
end
