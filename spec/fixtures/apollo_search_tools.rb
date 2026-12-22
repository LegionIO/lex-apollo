# frozen_string_literal: true

# Run in a fresh process with the installed LegionIO host and candidate gem.
# Use the real builder, tool discovery, MCP server and Apollo runner methods.
# Only the data, embedding and search backends are replaced for this process.
require 'delegate'
require 'legion/logging'
require 'legion/settings'
require 'legion/transport'
require 'legion/extensions/helpers/lex'
require 'legion/extensions/actors/subscription'
require 'legion/extensions/builders/runners'
require 'legion/extensions/apollo'
require_relative 'apollo_database'
require 'legion/extensions/apollo/actors/gas_subscriber'
require 'legion/extensions/apollo/actors/ingest'
require 'legion/extensions/apollo/actors/query_responder'
require 'legion/extensions/apollo/actors/writeback_store'
require 'legion/extensions/apollo/actors/writeback_vectorize'
require 'legion/tools/base'
require 'legion/tools/discovery'
require 'mcp'
require 'legion/mcp/tool_adapter'

module ApolloSearchTools
  class << self
    def run(**)
      Legion::Settings[:extensions][:apollo][:query][:default_limit] = 9
      Legion::Settings[:extensions][:apollo][:query][:retrieval_limit] = 7
      verify_subscriptions
      searches = []
      install_backends(searches: searches)
      verify_runner(runner: Legion::Extensions::Apollo::Runners::Knowledge, field: :query,
                    functions: %i[query_knowledge handle_query retrieve_relevant], searches: searches)
      verify_runner(runner: Legion::Extensions::Apollo::Runners::Request, field: :text,
                    functions: %i[query retrieve], searches: searches)
      puts 'Apollo host checks passed for five MCP search tools'
    end

    private

    def verify_subscriptions
      [
        [Legion::Extensions::Apollo::Actor::GasSubscriber, :process, true],
        [Legion::Extensions::Apollo::Actor::Ingest, :handle_ingest, true],
        [Legion::Extensions::Apollo::Actor::QueryResponder, :handle_request, false],
        [Legion::Extensions::Apollo::Actor::WritebackStore, :handle_ingest, true],
        [Legion::Extensions::Apollo::Actor::WritebackVectorize, :handle_vectorize, false]
      ].each do |actor_class, function, use_runner|
        actor = actor_class.allocate
        raise "wrong settings for #{actor_class}" unless actor.settings[:query][:default_limit] == 9
        raise "wrong dispatch for #{actor_class}" unless actor.find_function({}).to_sym == function && actor.runner_class.respond_to?(function)
        raise "wrong execution flags for #{actor_class}" unless actor.use_runner? == use_runner && !actor.check_subtask? && !actor.generate_task?
        raise "custom retry policy on #{actor_class}" unless actor.method(:reject_or_retry).owner == Legion::Extensions::Actors::Subscription
      end
    end

    def install_backends(searches:)
      Legion::Extensions::Apollo::Runners::Embedding.define_singleton_method(:generate) { |**| { vector: [1.0], provenance: {} } }
      Legion::Extensions::Apollo::Runners::Search.define_singleton_method(:semantic_search) do |**input|
        searches << input
        { success: true, entries: [], count: 0 }
      end
    end

    def verify_runner(runner:, functions:, field:, searches:)
      builder = Object.new.extend(Legion::Extensions::Builder::Runners)
      builder.send(:ensure_lex_helpers, runner, runner.name)
      raise 'metadata exposed' if runner.public_instance_methods(false).intersect?(%i[segments lex_filename reference_evidence entry_restricted?])

      [runner, SimpleDelegator.new(runner).extend(runner)].each do |receiver|
        raise 'wrong identity' unless receiver.lex_filename == 'apollo' && receiver.method(:segments).owner == Legion::Extensions::Helpers::Base
        raise 'wrong configuration' unless receiver.settings[:query][:retrieval_limit] == 7
        raise 'missing logger' unless receiver.method(:handle_exception).owner == Legion::Logging::Helper
      end
      functions.each do |function|
        verify_tool(runner: runner, function: function, input: { field => 'timer' }, searches: searches)
      end
    end

    def discovered_tool(runner:, function:)
      options = Legion::Tools::Discovery.send(:build_schema_from_args, runner.method(function).parameters)
      definition = runner.definition_for(function)
      raise "missing local-only definition for #{function}" unless definition[:remote_invocable] == false

      tool = Legion::Tools::Discovery.send(:build_tool_class, ext: Legion::Extensions::Apollo, runner_mod: runner,
                                           func_name: function, meta: { options: options }, defn: definition, deferred: false)
      Legion::MCP::ToolAdapter.from_legion_tool(tool)
    end

    def invoke(tool:, arguments:)
      server = MCP::Server.new(name: 'apollo_spec', version: '1', tools: [tool])
      request = { jsonrpc: '2.0', id: 'search', method: 'tools/call', params: { name: tool.tool_name, arguments: arguments } }
      Legion::JSON.load(server.handle_json(Legion::JSON.dump(request))).fetch(:result)
    end

    def verify_tool(runner:, function:, input:, searches:)
      tool = discovered_tool(runner: runner, function: function)
      filters = { min_confidence: 0.6, tags: ['garden'], tag_match: 'all' }
      default = %i[retrieve retrieve_relevant].include?(function) ? 7 : 9
      [[{ limit: 2 }, 2], [{ limit: 2.0 }, 2], [{}, default]].each do |options, expected|
        searches.clear
        response = invoke(tool: tool, arguments: input.merge(filters, options))
        result = Legion::JSON.load(response.dig(:content, 0, :text))
        raise "dispatch failed for #{function}" unless response[:isError] != true && result[:success] && searches.one?

        search = searches.first
        raise "wrong limit for #{function}" unless search[:limit].is_a?(Integer) && search[:limit] == expected
        raise "filters lost for #{function}" unless search.slice(*filters.keys) == filters
      end
      verify_private_input(tool: tool, input: input, searches: searches)
      verify_bad_limits(runner: runner, function: function, tool: tool, input: input)
    end

    def verify_private_input(tool:, input:, searches:)
      searches.clear
      reply = invoke(tool: tool, arguments: input.merge(tags: ['partner:fixture']))
      result = Legion::JSON.load(reply.dig(:content, 0, :text))
      raise 'private input reached search' unless searches.empty? && result[:error] == 'private_gaia_state'
    end

    def verify_bad_limits(runner:, function:, tool:, input:)
      calls = 0
      trace = TracePoint.new(:call) do |event|
        calls += 1 if event.defined_class == runner && event.method_id == function
      end
      trace.enable do
        invoke(tool: tool, arguments: input.merge(limit: 1))
        raise "runner trace missed a valid call for #{function}" unless calls == 1

        ['2', 0, -1, 1.5, nil, true].each do |limit|
          reply = invoke(tool: tool, arguments: input.merge(limit: limit))
          raise "MCP accepted invalid limit for #{function}" unless reply[:isError] && reply.dig(:content, 0, :text).include?('limit')
        end
      end
      raise "invalid input reached #{function}" unless calls == 1
    end
  end
end

ApolloSearchTools.run
