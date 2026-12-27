# frozen_string_literal: true

ENV['LEGION_DNS_BOOTSTRAP'] = 'false'

require 'bundler/setup'
require 'legion/logging'
require 'legion/settings'
require 'legion/cache/helper'
require 'legion/crypt/helper'
require 'legion/data/helper'
require 'legion/json/helper'
require 'legion/transport'

require 'sequel'
require 'sequel/extensions/pg_array'
require 'digest'

module ApolloSpecOutput
  def self.parse(stdout)
    payload = stdout.split('APOLLO_RESULT=', 2).last
    depth = 0
    in_string = false
    escaped = false

    payload.each_char.with_index do |character, index|
      if in_string
        if escaped
          escaped = false
        elsif character == '\\'
          escaped = true
        elsif character == '"'
          in_string = false
        end
      elsif character == '"'
        in_string = true
      elsif ['{', '['].include?(character)
        depth += 1
      elsif ['}', ']'].include?(character)
        depth -= 1
        return Legion::JSON.load(payload[0..index]) if depth.zero?
      end
    end

    Legion::JSON.load(payload)
  end
end

module ApolloSpecEmbedding
  def self.result(vector: [1.0, 0.0], task: :document, model: 'test', provider: 'test', instance: 'test', **)
    provenance = {
      space_id: Digest::SHA256.hexdigest([provider, model, instance, vector.length].join(':')),
      provider: provider, model: model, instance: instance, model_revision: nil, identity_source: 'instance',
      dimensions: vector.length, task: task.to_s, prefixes: { document: '', query: '' }, normalization: 'none'
    }
    { vector: vector, model: model, provider: provider, instance: instance,
      dimensions: vector.length, tokens: 0, embedding_provenance: provenance }
  end
end

module Legion
  module Extensions
    # Capture the native definition DSL's positional operation name and fields.
    # The installed host exercises discovery and MCP in fixtures/apollo_search_tools.rb.
    module Definitions
      def definition(name, **fields)
        @definitions ||= {}
        @definitions[name] = fields
      end

      def definition_for(name, **)
        @definitions.fetch(name)
      end
    end

    module Helpers
      module Lex
        include Legion::Logging::Helper
        include Legion::Settings::Helper
        include Legion::Cache::Helper
        include Legion::Crypt::Helper
        include Legion::Data::Helper
        include Legion::JSON::Helper
        include Legion::Transport::Helper
      end
    end

    module Actors
      class Every
        include Legion::Extensions::Helpers::Lex
      end

      class Subscription
        include Legion::Extensions::Helpers::Lex

        def self.check_subtask(value)
          @check_subtask = value
        end

        def self.use_runner(value)
          @use_runner = value
        end

        def enabled? = true
      end
    end
  end
end

require 'legion/extensions/apollo'

RSpec.configure do |config|
  config.before(:suite) { require 'fixtures/apollo_database' }
  config.after(:suite) { Legion::Data::Connection.shutdown }

  config.before do |example|
    Legion::Settings[:data][:connected] = example.metadata[:apollo_database] == true
    next if example.metadata[:apollo_database]

    hide_const('Legion::Data::Model::Apollo')
    hide_const('Legion::Data::Model::TaskLog')
  end

  config.around(:each, :apollo_database) do |example|
    database = Legion::Data::Connection.sequel
    database.transaction(rollback: :always, auto_savepoint: true) { example.run }
  ensure
    database.loggers.clear
  end

  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end
