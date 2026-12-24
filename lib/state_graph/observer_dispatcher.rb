module StateGraph
  # @api private
  # Dispatches TraceStep notifications to observers while isolating observer errors.
  class ObserverDispatcher
    DEFAULT_ERROR_HANDLER = lambda do |error, trace_step|
      warn "[StateGraph] observer failed on step #{trace_step.step_number} (#{trace_step.node_name.inspect}): " \
           "#{error.class}: #{error.message}"
    end

    def initialize(observers: [], on_error: DEFAULT_ERROR_HANDLER)
      raise ConfigurationError, "on_observer_error must respond to #call" unless on_error.respond_to?(:call)

      observer_list = Collection.wrap(observers)
      observer_list.each do |observer|
        raise ConfigurationError, "Observers must respond to #call" unless observer.respond_to?(:call)
      end

      @observers = observer_list.dup.freeze
      @on_error = on_error
      freeze
    end

    def notify(trace_step)
      observers.each do |observer|
        observer.call(trace_step)
      rescue StandardError => e
        on_error.call(e, trace_step)
      end
    end

    private

    attr_reader :observers, :on_error
  end
end
