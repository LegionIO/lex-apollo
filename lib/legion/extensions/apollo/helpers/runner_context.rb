# frozen_string_literal: true

module Legion
  module Extensions
    module Apollo
      module Helpers
        # A host that extends a runner does not share its extension namespace.
        # Native settings and logging helpers use this metadata on both receivers.
        module RunnerContext
          def segments(**)
            [:apollo]
          end

          # The logging helper uses this name for structured exception events.
          def lex_filename(**)
            segments.join('_')
          end
        end
      end
    end
  end
end
