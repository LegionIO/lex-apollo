# frozen_string_literal: true

require 'legion/logging'
require 'legion/extensions/apollo/settings'
require 'legion/json'
require 'legion/transport'
require 'legion/extensions/apollo/version'
require 'legion/extensions/apollo/helpers/confidence'
require 'legion/extensions/apollo/helpers/similarity'
require 'legion/extensions/apollo/helpers/embedding'
require 'legion/extensions/apollo/helpers/storage'
require 'legion/extensions/apollo/helpers/graph_query'
require 'legion/extensions/apollo/helpers/tag_normalizer'
require 'legion/extensions/apollo/helpers/capability'
require 'legion/extensions/apollo/helpers/writeback'
require 'legion/extensions/apollo/helpers/data_models'
require 'legion/extensions/apollo/helpers/reference_evidence'
require 'legion/extensions/apollo/gaia_integration'
require 'legion/extensions/apollo/runners/knowledge'
require 'legion/extensions/apollo/runners/writeback'
require 'legion/extensions/apollo/runners/expertise'
require 'legion/extensions/apollo/runners/maintenance'
require 'legion/extensions/apollo/runners/entity_extractor'
require 'legion/extensions/apollo/runners/embedding'
require 'legion/extensions/apollo/runners/search'
require 'legion/extensions/apollo/runners/entity_watchdog'
require 'legion/extensions/apollo/runners/contradictions'
require 'legion/extensions/apollo/runners/gas'
require 'legion/extensions/apollo/runners/request'
require 'legion/extensions/apollo/runners/query_response'
require 'legion/extensions/apollo/api' if defined?(Sinatra)

require 'legion/extensions/apollo/transport/exchanges/apollo'
require 'legion/extensions/apollo/transport/exchanges/llm_audit'
require 'legion/extensions/apollo/transport/queues/ingest'
require 'legion/extensions/apollo/transport/queues/query'
require 'legion/extensions/apollo/transport/queues/gas'
require 'legion/extensions/apollo/transport/messages/ingest'
require 'legion/extensions/apollo/transport/messages/query'
require 'legion/extensions/apollo/transport/messages/writeback'
require 'legion/extensions/apollo/transport/queues/writeback_store'
require 'legion/extensions/apollo/transport/queues/writeback_vectorize'

module Legion
  module Extensions
    module Apollo
      extend Legion::Logging::Helper
      extend Legion::Extensions::Core if Legion::Extensions.const_defined? :Core, false

      def self.remote_invocable?
        false
      end
    end
  end
end
