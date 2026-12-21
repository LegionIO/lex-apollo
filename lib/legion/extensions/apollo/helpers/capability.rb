# frozen_string_literal: true

require 'legion/data'
require 'legion/data/helper'
require 'legion/llm'
require 'legion/settings/helper'
require 'legion/extensions/apollo/settings'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module Capability
          include Legion::Data::Helper
          include Legion::Settings::Helper

          private

          def capability_can_embed?
            Legion::LLM.started? && Legion::LLM.can_embed?
          end

          def capability_can_write?
            return false unless settings[:data][:apollo_write] == true && data_connected? == true && defined?(Legion::Data::Model::Apollo::Entry)

            data_can_write?(Legion::Data::Model::Apollo::Entry.table_name)
          end
        end
      end
    end
  end
end
