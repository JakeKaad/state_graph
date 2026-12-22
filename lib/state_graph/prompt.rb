module StateGraph
  # Immutable prompt separating static cacheable system instructions from dynamic messages.
  Prompt = Data.define(:system_instructions, :messages)

  class Prompt
    def initialize(system_instructions: [], messages: [])
      system_instructions = Collection.wrap(system_instructions).map(&:to_s).freeze
      messages = Collection.wrap(messages).dup.freeze
      super
    end
  end
end
