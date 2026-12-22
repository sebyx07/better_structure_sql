# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE TYPE statements for enums, composite and range types
    class TypeGenerator < Base
      # Generates CREATE TYPE statement
      #
      # @param type [Hash] Type metadata (enum, composite, range or domain)
      # @return [String] SQL statement
      # @raise [GenerationError] For any other type, which would be missing from the dump
      def generate(type)
        case type[:type]
        when 'enum'
          generate_enum(type)
        when 'composite'
          generate_composite(type)
        when 'range'
          generate_range(type)
        when 'domain'
          DomainGenerator.new(config, adapter).generate(type)
        else
          raise GenerationError, "Cannot dump type #{type_name(type)}: unknown kind of type #{type[:type].inspect}"
        end
      end

      private

      def generate_enum(type)
        values = type[:values].map { |value| quote_literal(value) }.join(', ')
        "CREATE TYPE #{type_name(type)} AS ENUM (#{values});"
      end

      def generate_composite(type)
        # NOTE: PostgreSQL does not support IF NOT EXISTS for composite types
        attrs = type[:attributes].map do |attr|
          definition = "#{quote_identifier(attr[:name])} #{attr[:type]}"
          attr[:collation] ? "#{definition} COLLATE #{attr[:collation]}" : definition
        end.join(', ')
        "CREATE TYPE #{type_name(type)} AS (#{attrs});"
      end

      def generate_range(type)
        options = ["SUBTYPE = #{type[:subtype]}"]
        options << "SUBTYPE_OPCLASS = #{type[:subtype_opclass]}" if type[:subtype_opclass]
        options << "COLLATION = #{type[:collation]}" if type[:collation]
        options << "CANONICAL = #{type[:canonical]}" if type[:canonical]
        options << "SUBTYPE_DIFF = #{type[:subtype_diff]}" if type[:subtype_diff]
        options << "MULTIRANGE_TYPE_NAME = #{type[:multirange_type_name]}" if type[:multirange_type_name]
        "CREATE TYPE #{type_name(type)} AS RANGE (#{options.join(', ')});"
      end

      def type_name(type)
        qualified_identifier(type[:schema], type[:name])
      end

      def quote_literal(value)
        "'#{value.gsub("'", "''")}'"
      end
    end
  end
end
