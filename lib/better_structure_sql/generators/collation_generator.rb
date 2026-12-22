# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE COLLATION statements
    class CollationGenerator < Base
      # The comment names the schema: pg_catalog is searched first, and could have a collation of that name.
      #
      # @param collation [Hash] Collation metadata with :name, :schema, :provider, :deterministic,
      #   :locale (or :lc_collate and :lc_ctype), and optional :rules and :comment
      # @return [String] SQL statement, followed by COMMENT ON COLLATION when there is a comment
      def generate(collation)
        schema, name, comment = collation.values_at(:schema, :name, :comment)
        statements = ["CREATE COLLATION #{qualified_identifier(schema, name)} (#{options(collation).join(', ')});"]
        statements << "COMMENT ON COLLATION #{quote_identifier(schema)}.#{quote_identifier(name)} IS #{quote_literal(comment)};" if comment && config.include_comments
        statements.join("\n")
      end

      private

      def options(collation)
        options = ["PROVIDER = #{collation[:provider]}"]
        if collation[:locale]
          options << "LOCALE = #{quote_literal(collation[:locale])}"
        else
          options << "LC_COLLATE = #{quote_literal(collation[:lc_collate])}" << "LC_CTYPE = #{quote_literal(collation[:lc_ctype])}"
        end
        options << 'DETERMINISTIC = false' unless collation[:deterministic]
        options << "RULES = #{quote_literal(collation[:rules])}" if collation[:rules]
        options
      end

      def quote_literal(value)
        "'#{value.gsub("'", "''")}'"
      end
    end
  end
end
