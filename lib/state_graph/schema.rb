require "json"

module StateGraph
  # Thin duck-typed wrapper pairing a JSON Schema Hash with a consumer parser callable.
  class Schema
    DEFAULT_PARSER_ERRORS = [ JSON::ParserError, ArgumentError, TypeError, KeyError, NoMatchingPatternError ].freeze
    FENCED_JSON_PATTERN = /```(json)?[ \t]*\r?\n(.*?)\r?\n?[ \t]*```/im

    attr_reader :name, :json_schema, :parser, :symbolize_keys, :validator, :parser_errors

    # validator: object responding to #errors_for(Hash) -> Array[String] (default: SchemaValidator).
    # parser_errors: exception classes raised by +parser+ that become retryable SchemaValidationErrors.
    def initialize(name:, json_schema:, parser:, symbolize_keys: true, validator: nil, parser_errors: DEFAULT_PARSER_ERRORS)
      normalized_name = name.to_s.strip
      raise ConfigurationError, "Schema name must not be blank" if normalized_name.empty?
      raise ConfigurationError, "Schema json_schema must be a Hash" unless json_schema.is_a?(Hash)
      raise ConfigurationError, "Schema parser must respond to #call" unless parser.respond_to?(:call)

      @name = normalized_name
      @json_schema = deep_freeze(json_schema)
      @parser = parser
      @symbolize_keys = !!symbolize_keys
      @validator = validator || SchemaValidator.new(json_schema)
      @parser_errors = Collection.wrap(parser_errors).dup.freeze
    end

    def to_json_schema
      json_schema
    end

    def parse(raw_or_hash)
      data = extract_hash(raw_or_hash)
      ensure_conforms!(data, raw_or_hash)
      normalized = symbolize_keys ? deep_symbolize_keys(data) : data
      parser.call(normalized)
    rescue SchemaValidationError
      raise
    rescue *parser_errors => e
      raise SchemaValidationError.new(
        "#{name} validation failed: #{e.message}",
        raw_payload: raw_or_hash,
        validation_error: e
      )
    end

    private

    def ensure_conforms!(data, raw_or_hash)
      problems = validator.errors_for(data)
      return if problems.empty?

      raise SchemaValidationError.new(
        "#{name} does not match JSON Schema: #{problems.join("; ")}",
        raw_payload: raw_or_hash
      )
    end

    def extract_hash(raw_or_hash)
      parsed = case raw_or_hash
      when String
        parse_json_string(raw_or_hash)
      when Hash
        raw_or_hash
      else
        raise SchemaValidationError.new(
          "#{name} expected JSON String or Hash, got #{raw_or_hash.class}",
          raw_payload: raw_or_hash
        )
      end

      return parsed if parsed.is_a?(Hash)

      raise SchemaValidationError.new(
        "#{name} expected JSON object, got #{parsed.class}",
        raw_payload: raw_or_hash
      )
    end

    def parse_json_string(text)
      JSON.parse(text)
    rescue JSON::ParserError => e
      candidates = fenced_json_candidates(text)
      raise if candidates.empty?

      last_error = e
      candidates.each do |candidate|
        return JSON.parse(candidate)
      rescue JSON::ParserError => parse_error
        last_error = parse_error
      end

      raise last_error
    end

    def fenced_json_candidates(text)
      # @type var tagged: Array[String]
      tagged = []
      # @type var untagged: Array[String]
      untagged = []
      text.scan(FENCED_JSON_PATTERN) do |tag, body|
        if body.is_a?(String)
          tag ? tagged << body : untagged << body
        end
      end
      tagged + untagged
    end

    def deep_symbolize_keys(value)
      case value
      when Hash
        result = Hash.new
        value.each do |key, entry|
          result[key.respond_to?(:to_sym) ? key.to_sym : key] = deep_symbolize_keys(entry)
        end
        result
      when Array
        value.map { |entry| deep_symbolize_keys(entry) }
      else
        value
      end
    end

    def deep_freeze(value)
      case value
      when Hash
        result = Hash.new
        value.each do |key, entry|
          result[deep_freeze(key)] = deep_freeze(entry)
        end
        result.freeze
      when Array
        value.map { |entry| deep_freeze(entry) }.freeze
      else
        value.frozen? ? value : value.dup.freeze
      end
    end
  end
end
