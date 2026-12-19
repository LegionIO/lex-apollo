# frozen_string_literal: true

require 'spec_helper'
require 'mcp'
require 'legion/mcp/tool_adapter'
require 'legion/tools/base'
require 'legion/tools/discovery'

RSpec.describe 'Apollo search tools' do
  def discovered_tool(runner:, function:, **)
    discovery = Legion::Tools::Discovery
    options = discovery.send(:build_schema_from_args, runner.method(function).parameters)
    definition = runner.definition_for(function)
    tool_class = discovery.send(:build_tool_class, ext: Legion::Extensions::Apollo, runner_mod: runner,
                                func_name: function, meta: { options: options }, defn: definition, deferred: false)
    Legion::MCP::ToolAdapter.from_legion_tool(tool_class)
  end

  def invoke(tool:, arguments:, **)
    server = MCP::Server.new(name: 'apollo_spec', version: '1', tools: [tool])
    request = { jsonrpc: '2.0', id: 'search', method: 'tools/call', params: { name: tool.tool_name, arguments: arguments } }
    Legion::JSON.load(server.handle_json(Legion::JSON.dump(request)))
  end

  def expect_success(reply)
    expect(reply).not_to have_key(:error)
    expect(reply.dig(:result, :isError)).not_to be(true)
    expect(Legion::JSON.load(reply.dig(:result, :content, 0, :text))).to include(success: true)
  end

  invalid_limits = ['2', 0, -1, 1.5, nil, true].freeze
  [
    [Legion::Extensions::Apollo::Runners::Knowledge, :query, %i[query_knowledge handle_query retrieve_relevant]],
    [Legion::Extensions::Apollo::Runners::Request, :text, %i[query retrieve]]
  ].each do |runner, field, functions|
    functions.each do |function|
      context "#{runner}.#{function}" do
        let!(:tool) { discovered_tool(runner: runner, function: function) }
        let(:arguments) { { field => 'timer' } }

        it 'delivers a positive integer limit and typed filters through the MCP adapter' do
          input = arguments.merge(limit: 2, min_confidence: 0.6, tags: %w[timer], tag_match: 'all')
          expect(runner).to receive(function).with(hash_including(input)).once.and_return(success: true, entries: [])
          expect_success(invoke(tool: tool, arguments: input))
        end

        it 'leaves an omitted limit up to the runner' do
          expect(runner).to receive(function).with(hash_excluding(:limit)).once.and_return(success: true, entries: [])
          expect_success(invoke(tool: tool, arguments: arguments))
        end

        it 'passes integer-valued JSON numbers to semantic search as Ruby integers' do
          knowledge = Legion::Extensions::Apollo::Runners::Knowledge
          entry = double('entry', db: :test)
          [runner, knowledge].uniq.each { |mod| allow(mod).to receive(:data_model_entry).and_return(entry) }
          allow(knowledge).to receive(:data_model_access_log).and_return(:available)
          allow(Legion::Extensions::Apollo::Runners::Embedding).to receive(:generate).and_return(vector: [1.0], provenance: {})
          expect(Legion::Extensions::Apollo::Runners::Search).to receive(:semantic_search)
            .with(hash_including(limit: an_instance_of(Integer).and(eq(2)))).and_return(entries: [])
          expect_success(invoke(tool: tool, arguments: arguments.merge(limit: 2.0)))
        end

        it 'rejects strings, zero, negative and fractional limits before the runner' do
          expect(runner).not_to receive(function)
          invalid_limits.each do |limit|
            result = invoke(tool: tool, arguments: arguments.merge(limit: limit))
            expect(result.dig(:result, :isError)).to be(true)
            expect(result.dig(:result, :content, 0, :text)).to include('limit')
          end
        end
      end
    end
  end
end
