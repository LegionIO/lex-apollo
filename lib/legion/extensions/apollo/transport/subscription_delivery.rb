# frozen_string_literal: true

module Legion
  module Extensions
    module Apollo
      module Transport
        module SubscriptionDelivery
          # Pooled subscriptions can be prepared before the host evaluates
          # enabled?. Disabled writers must never compete for these deliveries.
          def prepare
            super if enabled?
          end

          def activate
            super if enabled?
          end

          private

          def dispatch_runner(message, runner_cls, function, _check_subtask, _generate_task)
            raise IOError, 'Apollo is not accepting new work' unless extension_dispatch_allowed?

            result = runner_cls.public_send(function, **message)
            raise IOError, "Apollo delivery failed: #{result.inspect}" unless result.is_a?(Hash) && result[:success] != false && !result[:error]

            result
          end
        end
      end
    end
  end
end
