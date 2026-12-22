module StateGraph
  # Execution context passed to nodes that accept a context keyword argument.
  Context = Data.define(:step_number, :node_name, :metadata, :trace)

  class Context
    def initialize(step_number:, node_name:, metadata: {}, trace: [])
      metadata = metadata.dup.freeze
      trace = trace.dup.freeze
      super
    end
  end
end
