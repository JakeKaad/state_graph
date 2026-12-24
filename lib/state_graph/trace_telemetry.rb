module StateGraph
  # Shared trace aggregation helpers for results and errors carrying a TraceStep list.
  module TraceTelemetry
    def total_duration_ms
      trace.sum(&:duration_ms)
    end

    def total_usage
      trace.reduce(Usage.new) do |acc, step|
        step_usage = step.metadata[:usage]
        step_usage.is_a?(Usage) ? acc + step_usage : acc
      end
    end

    def thinking
      trace.each_with_object(Array.new) do |step, collected|
        entry = step.metadata[:thinking]
        case entry
        when Thinking
          collected << entry
        when Array
          entry.each { |item| collected << item if item.is_a?(Thinking) }
        end
      end.freeze
    end
  end
end
