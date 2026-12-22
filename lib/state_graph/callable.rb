module StateGraph
  # Invokes plain callables with optional keyword context: argument without forcing inheritance.
  module Callable
    class << self
      def call_with_optional_context(callable, state, context)
        if accepts_context_keyword?(callable)
          callable.call(state, context: context)
        else
          callable.call(state)
        end
      end

      def accepts_context_keyword?(callable)
        target = callable.respond_to?(:parameters) ? callable : callable.method(:call)
        target.parameters.any? do |kind, param_name|
          kind == :keyrest || ((kind == :key || kind == :keyreq) && param_name == :context)
        end
      end
    end
  end
end
