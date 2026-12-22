# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE TEXT SEARCH statements for dictionaries and configurations
    class TextSearchGenerator < Base
      # Generates the statements creating a dictionary or a configuration
      #
      # @param object [Hash] Text search object metadata
      # @return [String] SQL statement(s)
      def generate(object)
        dictionary = object[:type] == 'dictionary'
        target = "TEXT SEARCH #{dictionary ? 'DICTIONARY' : 'CONFIGURATION'} #{reference([object[:schema], object[:name]])}"

        statements = dictionary ? [dictionary_statement(target, object)] : configuration_statements(target, object)
        statements << comment_statement(target, object[:comment]) if object[:comment] && config.include_comments
        statements.join("\n")
      end

      private

      def dictionary_statement(target, dictionary)
        options = ["TEMPLATE = #{reference(dictionary[:template])}", dictionary[:options]].compact
        "CREATE #{target} (#{options.join(', ')});"
      end

      def configuration_statements(target, configuration)
        mappings = configuration[:mappings].map do |mapping|
          "ALTER #{target}\n  " \
            "ADD MAPPING FOR #{quote_identifier_list(mapping[:tokens])}\n  " \
            "WITH #{mapping[:dictionaries].map { |dictionary| reference(dictionary) }.join(', ')};"
        end
        ["CREATE #{target} (PARSER = #{reference(configuration[:parser])});", *mappings]
      end

      def comment_statement(target, comment)
        "COMMENT ON #{target} IS '#{comment.gsub("'", "''")}';"
      end

      # The schema is always written: PostgreSQL looks a bare name up in pg_catalog
      # first, whose configurations are named after languages ("french")
      #
      # @param schema_and_name [Array(String, String)]
      # @return [String] Schema-qualified, quoted name
      def reference(schema_and_name)
        schema_and_name.map { |part| quote_identifier(part) }.join('.')
      end
    end
  end
end
