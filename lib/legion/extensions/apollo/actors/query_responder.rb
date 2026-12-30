# frozen_string_literal: true

require 'legion/extensions/apollo/runners/query_response'
require 'legion/extensions/apollo/transport/subscription_delivery'

module Legion
  module Extensions
    module Apollo
      module Actor
        class QueryResponder < Legion::Extensions::Actors::Subscription
          include Legion::Extensions::Apollo::Transport::SubscriptionDelivery

          check_subtask false
          use_runner false

          def runner_class    = Legion::Extensions::Apollo::Runners::QueryResponse
          def runner_function = 'handle_request'

          def process_message(message, metadata, delivery_info, **)
            super(message, metadata, delivery_info).tap do |request|
              request[:reply_to] = metadata.reply_to if metadata.respond_to?(:reply_to) && metadata.reply_to
              request[:correlation_id] = metadata.correlation_id if metadata.respond_to?(:correlation_id) && metadata.correlation_id
            end
          end

          private

          # Hosts that supply task_id own confirmation and the complete RPC
          # envelope, including when the delivery has no task. LegionIO 1.9.52
          # omits the reply fields when republishing through its older protocol.
          def republish_with_retry_count(_delivery_info, metadata, payload, new_count, **context)
            return super if context.key?(:task_id)

            headers = (metadata&.headers || {}).merge(Legion::Extensions::Actors::RetryPolicy::RETRY_COUNT_HEADER => new_count)
            @queue.channel.default_exchange.publish(
              payload, routing_key: @queue.name, headers: headers, content_type: metadata&.content_type,
              content_encoding: metadata&.content_encoding, reply_to: metadata&.reply_to,
              message_id: metadata&.message_id, correlation_id: metadata&.correlation_id, persistent: true
            )
            true
          rescue IOError, SystemCallError, Timeout::Error, Bunny::Exception => e
            handle_exception(e, level: :warn, operation: 'apollo.query_responder.retry')
            false
          end
        end
      end
    end
  end
end
