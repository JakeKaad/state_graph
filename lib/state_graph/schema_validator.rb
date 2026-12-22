module StateGraph
  # Minimal pure-Ruby JSON Schema subset validator (type, enum, required, properties,
  # additionalProperties: false, items). Unsupported keywords are ignored; inject a
  # richer validator (e.g. json_schemer) via Schema's validator: option when needed.
  class SchemaValidator
    TYPE_CHECKS = {
      "object" => ->(v) { v.is_a?(Hash) },
      "array" => ->(v) { v.is_a?(Array) },
      "string" => ->(v) { v.is_a?(String) },
      "integer" => ->(v) { v.is_a?(Integer) },
      "number" => ->(v) { v.is_a?(Numeric) },
      "boolean" => ->(v) { v == true || v == false },
      "null" => ->(v) { v.nil? }
    }.freeze

    def initialize(json_schema)
      @schema = stringify(json_schema)
    end

    # Returns an Array of human-readable error strings (empty when valid).
    def errors_for(data)
      # @type var errors: Array[String]
      errors = []
      validate(stringify(data), schema, "$", errors)
      errors
    end

    private

    attr_reader :schema

    def validate(value, schema, path, errors)
      return unless schema.is_a?(Hash)
      return unless validate_type(value, schema["type"], path, errors)
      return unless validate_enum(value, schema, path, errors)

      validate_numeric_bounds(value, schema, path, errors) if value.is_a?(Numeric)
      validate_string_bounds(value, schema, path, errors) if value.is_a?(String)
      validate_object(value, schema, path, errors) if value.is_a?(Hash)
      if value.is_a?(Array)
        validate_array_bounds(value, schema, path, errors)
        validate_items(value, schema, path, errors) if schema["items"]
      end
    end

    def validate_type(value, type, path, errors)
      return true if type.nil?

      allowed = Collection.wrap(type).map(&:to_s)
      return true if allowed.any? { |name| TYPE_CHECKS.fetch(name, ->(_v) { true }).call(value) }

      errors << "#{path} expected #{allowed.join(" or ")}, got #{value.class}"
      false
    end

    def validate_enum(value, schema, path, errors)
      return true unless schema.key?("enum")
      return true if schema["enum"].include?(value)

      errors << "#{path} must be one of #{schema["enum"].inspect}"
      false
    end

    def validate_object(value, schema, path, errors)
      properties = schema["properties"] || {}
      Collection.wrap(schema["required"]).each do |key|
        errors << "#{path} is missing required property '#{key}'" unless value.key?(key.to_s)
      end
      value.each do |key, entry|
        if properties.key?(key)
          validate(entry, properties[key], "#{path}.#{key}", errors)
        elsif schema["additionalProperties"] == false
          errors << "#{path} has unexpected property '#{key}'"
        end
      end
    end

    def validate_items(value, schema, path, errors)
      value.each_with_index { |entry, index| validate(entry, schema["items"], "#{path}[#{index}]", errors) }
    end

    def validate_numeric_bounds(value, schema, path, errors)
      min = schema["minimum"]
      errors << "#{path} must be >= #{min}" if min.is_a?(Numeric) && value < min

      max = schema["maximum"]
      errors << "#{path} must be <= #{max}" if max.is_a?(Numeric) && value > max
    end

    def validate_string_bounds(value, schema, path, errors)
      min_len = schema["minLength"]
      errors << "#{path} length must be >= #{min_len}" if min_len.is_a?(Integer) && value.length < min_len

      max_len = schema["maxLength"]
      errors << "#{path} length must be <= #{max_len}" if max_len.is_a?(Integer) && value.length > max_len
    end

    def validate_array_bounds(value, schema, path, errors)
      min_items = schema["minItems"]
      errors << "#{path} must have at least #{min_items} items" if min_items.is_a?(Integer) && value.length < min_items

      max_items = schema["maxItems"]
      errors << "#{path} must have at most #{max_items} items" if max_items.is_a?(Integer) && value.length > max_items
    end

    def stringify(value)
      case value
      when Hash
        # @type var result: Hash[String, untyped]
        result = {}
        value.each { |k, v| result[k.to_s] = stringify(v) }
        result
      when Array then value.map { |entry| stringify(entry) }
      when Symbol then value.to_s
      else value
      end
    end
  end
end
