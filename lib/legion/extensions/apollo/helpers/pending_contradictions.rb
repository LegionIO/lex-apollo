# frozen_string_literal: true

module Legion
  module Extensions
    module Apollo
      module Helpers
        # Hosted runners and the timer share a queue. Detach the current batch
        # under the same lock used to append, then classify outside the lock.
        module PendingContradictions
          @entries = []
          @lock = Mutex.new

          def self.enqueue(entry_id:, **)
            @lock.synchronize do
              @entries << entry_id
              @entries.size
            end
          end

          def self.drain!(**)
            @lock.synchronize do
              batch = @entries
              @entries = []
              batch
            end
          end
        end
      end
    end
  end
end
