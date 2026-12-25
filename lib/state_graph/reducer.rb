module StateGraph
  # Combines parallel fan-out branch outputs into a single merged state in dispatch order.
  # Un-reduced concurrent writes delegate to on_conflict (default: RAISE, matching LangGraph).
  class Reducer
    Write = Data.define(:branch_index, :node_name, :value)
    Conflict = Data.define(:key, :base_value, :writes, :step_number)
    # @api private
    Branch = Data.define(:branch_index, :node_name, :input, :output)
    # @api private
    PendingWrite = Data.define(:branch, :key, :value, :update)
    private_constant :PendingWrite

    MISSING = Object.new.freeze
    private_constant :MISSING

    REPLACE = ->(_current, update) { update }
    APPEND = ->(current, update) { Collection.wrap(current) + Collection.wrap(update) }
    MERGE = lambda do |current, update|
      unless (current.nil? || current.is_a?(Hash)) && update.is_a?(Hash)
        raise ReducerError, "Reducer::MERGE requires Hash values (got #{current.class} and #{update.class})"
      end

      (current || {}).merge(update)
    end

    RAISE = lambda do |conflict|
      nodes = conflict.writes.map { |write| write.node_name.inspect }.join(", ")
      raise ReducerError.new(
        "Parallel branches #{nodes} all wrote #{conflict.key.inspect} in step #{conflict.step_number}; " \
        "configure a reducer for #{conflict.key.inspect} (e.g. StateGraph::Reducer::APPEND) or an on_conflict: rule",
        conflict: conflict
      )
    end
    LAST_WRITE_WINS = ->(conflict) { conflict.writes.last.value }
    FIRST_WRITE_WINS = ->(conflict) { conflict.writes.first.value }

    attr_reader :fields, :on_conflict, :merge

    def self.coerce(value)
      case value
      when nil then new
      when self then value
      when Hash then new(value)
      else
        return new(merge: value) if value.respond_to?(:call)

        raise ConfigurationError, "reducers must be nil, a Hash, a StateGraph::Reducer, or respond to #call"
      end
    end

    def initialize(fields = {}, on_conflict: RAISE, merge: nil)
      validated_fields = validate_fields!(fields)
      raise ConfigurationError, "on_conflict must respond to #call" unless on_conflict.respond_to?(:call)
      if !merge.nil? && !merge.respond_to?(:call)
        raise ConfigurationError, "merge reducer must respond to #call"
      end
      if !merge.nil? && !validated_fields.empty?
        raise ConfigurationError, "Cannot combine whole-state merge: reducer with per-field reducers"
      end

      @fields = validated_fields.freeze
      @on_conflict = on_conflict
      @merge = merge
      freeze
    end

    def call(base_state, branches, step_number: nil)
      return invoke_whole_state_merge(base_state, branches, step_number) unless merge.nil?

      grouped = collect_writes(base_state, branches)
      return base_state if grouped.empty?

      resolved = resolve_writes(base_state, grouped, step_number)
      apply_resolved(base_state, resolved, step_number)
    end

    private

    def validate_fields!(fields)
      raise ConfigurationError, "Reducer fields must be a Hash (got #{fields.class})" unless fields.is_a?(Hash)

      # @type var validated: Hash[Symbol | String, untyped]
      validated = {}
      fields.each do |key, fn|
        unless key.is_a?(Symbol) || key.is_a?(String)
          raise ConfigurationError, "Reducer field key must be a Symbol or String (got #{key.inspect})"
        end
        unless fn.respond_to?(:call)
          raise ConfigurationError, "Reducer for #{key.inspect} must respond to #call"
        end

        normalized_key = key.is_a?(String) && !key.frozen? ? key.dup.freeze : key
        validated[normalized_key] = fn
      end
      validated
    end

    def invoke_whole_state_merge(base_state, branches, step_number)
      wrap_errors("Whole-state reducer", step_number: step_number, state: base_state) do
        merge.call(base_state, branches.map(&:output))
      end
    end

    def collect_writes(base_state, branches)
      writes = branches.flat_map { |branch| extract_branch_writes(branch) }
      writes = writes.map { |pending| pending.with(key: normalize_key(pending.key)) } unless base_state.is_a?(Hash)
      writes.group_by(&:key)
    end

    def extract_branch_writes(branch)
      input = branch.input
      output = branch.output
      return [] if output.equal?(input)

      if input.is_a?(Hash) && output.is_a?(Hash)
        diff_hashes(branch, input, output)
      elsif input.is_a?(State) && output.is_a?(State)
        diff_states(branch, input, output)
      elsif input.is_a?(Data) && output.instance_of?(input.class)
        diff_data(branch, input, output)
      elsif output.is_a?(Hash) && !input.is_a?(Hash)
        output.map { |key, value| PendingWrite.new(branch: branch, key: key, value: value, update: value) }
      else
        raise ReducerError, "Branch #{branch.node_name.inspect} returned #{output.class}, incompatible with #{input.class}"
      end
    end

    def diff_hashes(branch, input, output)
      # @type var writes: Array[PendingWrite]
      writes = []
      output.each do |key, value|
        next if input.key?(key) && input[key] == value

        previous = input.key?(key) ? input[key] : MISSING
        writes << PendingWrite.new(branch: branch, key: key, value: value, update: compute_delta(previous, value))
      end
      writes
    end

    def diff_states(branch, input, output)
      # @type var writes: Array[PendingWrite]
      writes = []
      in_messages = input.messages
      out_messages = output.messages
      if out_messages != in_messages
        if out_messages.first(in_messages.size) == in_messages
          suffix = out_messages.drop(in_messages.size)
          writes << PendingWrite.new(branch: branch, key: :messages, value: out_messages, update: suffix) unless suffix.empty?
        elsif field_reducer_for(input, :messages)
          writes << PendingWrite.new(branch: branch, key: :messages, value: out_messages, update: out_messages)
        else
          raise ReducerError, "Branch #{branch.node_name.inspect} rewrote message history; configure a reducer for :messages"
        end
      end
      writes.concat(diff_hashes(branch, input.data, output.data))
      writes
    end

    def diff_data(branch, input, output)
      # @type var writes: Array[PendingWrite]
      writes = []
      input.members.each do |member|
        previous = input.public_send(member)
        value = output.public_send(member)
        next if previous == value

        writes << PendingWrite.new(branch: branch, key: member, value: value, update: compute_delta(previous, value))
      end
      writes
    end

    def compute_delta(previous, value)
      if previous.is_a?(Array) && value.is_a?(Array) && value.first(previous.size) == previous
        value.drop(previous.size)
      else
        value
      end
    end

    def resolve_writes(base_state, grouped, step_number)
      # @type var resolved: Hash[untyped, untyped]
      resolved = {}
      grouped.each do |key, writes|
        resolved[key] = resolve_key(base_state, key, writes, step_number)
      end
      resolved
    end

    def resolve_key(base_state, key, writes, step_number)
      reducer_fn = field_reducer_for(base_state, key)
      base_value = read_base_value(base_state, key)

      if reducer_fn
        fold_with_reducer(reducer_fn, base_value, writes, key, step_number, base_state)
      elsif base_state.is_a?(State) && key == :messages
        fold_with_reducer(APPEND, base_value, writes, key, step_number, base_state)
      elsif writes.size == 1
        writes.first.value
      else
        invoke_conflict_hook(key, base_value, writes, step_number, base_state)
      end
    end

    # APPEND receives only newly appended elements (unchanged input prefix stripped); all other reducers receive the branch's full written value.
    def fold_with_reducer(reducer_fn, base_value, writes, key, step_number, base_state)
      use_delta = reducer_fn.equal?(APPEND)
      wrap_errors("Reducer for #{key.inspect}", step_number: step_number, state: base_state) do
        writes.reduce(base_value) { |acc, pending| reducer_fn.call(acc, use_delta ? pending.update : pending.value) }
      end
    end

    def invoke_conflict_hook(key, base_value, pending_writes, step_number, base_state)
      writes = pending_writes.map do |pending|
        Write.new(branch_index: pending.branch.branch_index, node_name: pending.branch.node_name, value: pending.value)
      end.freeze
      conflict = Conflict.new(key: key, base_value: base_value, writes: writes, step_number: step_number)
      wrap_errors("on_conflict hook for #{key.inspect}", step_number: step_number, state: base_state, conflict: conflict) do
        on_conflict.call(conflict)
      end
    end

    def wrap_errors(label, step_number:, state:, conflict: nil)
      yield
    rescue ReducerError
      raise
    rescue StandardError => e
      raise ReducerError.new(
        "#{label} failed: #{e.class}: #{e.message}",
        step_number: step_number,
        state: state,
        conflict: conflict
      )
    end

    def normalize_key(key)
      key.respond_to?(:to_sym) ? key.to_sym : key
    end

    def field_reducer_for(base_state, key)
      return fields[key] if base_state.is_a?(Hash)

      normalized = normalize_key(key)
      fields[normalized] || (normalized.is_a?(Symbol) ? fields[normalized.to_s] : nil)
    end

    def read_base_value(base_state, key)
      case base_state
      when Hash
        base_state[key]
      when State
        normalized = normalize_key(key)
        normalized == :messages ? base_state.messages : base_state.data[normalized]
      when Data
        normalized = normalize_key(key)
        base_state.members.include?(normalized) ? base_state.public_send(normalized) : nil
      end
    end

    def apply_resolved(base_state, resolved, step_number)
      case base_state
      when Hash
        base_state.merge(resolved)
      when State
        apply_to_state(base_state, resolved)
      when Data
        apply_to_data(base_state, resolved, step_number)
      else
        raise ReducerError.new(
          "Fan-in requires a Hash, StateGraph::State, or Data.define state; pass a whole-state reducer via reducers:",
          step_number: step_number,
          state: base_state
        )
      end
    end

    def apply_to_state(base_state, resolved)
      messages = base_state.messages
      # @type var data_updates: Hash[Symbol, untyped]
      data_updates = {}
      resolved.each do |key, value|
        normalized = normalize_key(key)
        if normalized == :messages
          messages = value
        else
          data_updates[normalized] = value
        end
      end
      State.new(messages: messages, data: base_state.data.merge(data_updates))
    end

    def apply_to_data(base_state, resolved, step_number)
      members = base_state.members
      # @type var symbolized: Hash[Symbol, untyped]
      symbolized = {}
      resolved.each do |key, value|
        normalized = normalize_key(key)
        unless members.include?(normalized)
          raise ReducerError.new(
            "Unknown field #{normalized.inspect} for #{base_state.class}",
            step_number: step_number,
            state: base_state
          )
        end

        symbolized[normalized] = value
      end
      base_state.public_send(:with, **symbolized)
    end
  end
end
