# frozen_string_literal: true

require 'legion/extensions/apollo/runners/writeback'
require 'legion/extensions/apollo/transport/subscription_delivery'

module Legion
  module Extensions
    module Apollo
      module Actor
        class WritebackVectorize < Legion::Extensions::Actors::Subscription
          include Legion::Extensions::Apollo::Helpers::Capability
          include Legion::Extensions::Apollo::Transport::SubscriptionDelivery

          check_subtask false
          use_runner false

          def runner_class(**) = Legion::Extensions::Apollo::Runners::Writeback
          def runner_function = 'handle_vectorize'

          def enabled?(**) # rubocop:disable Legion/Extension/ActorEnabledSideEffects
            capability_can_embed?
          end
        end
      end
    end
  end
end
