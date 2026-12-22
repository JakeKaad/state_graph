module StateGraph
  # Monotonic millisecond timing helpers for step and adapter latency measurement.
  module Clock
    class << self
      def monotonic_ms
        Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
      end

      def elapsed_ms_since(started_at)
        [ monotonic_ms - started_at, 0 ].max
      end

      def utc_now
        Time.now.utc
      end
    end
  end
end
