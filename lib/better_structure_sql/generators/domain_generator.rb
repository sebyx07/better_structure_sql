# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE DOMAIN statements for custom types with constraints
    class DomainGenerator < Base
      # Generates CREATE DOMAIN statement
      #
      # A constraint marked `validated: false` is added by ALTER DOMAIN: CREATE DOMAIN does not
      # accept NOT VALID. That statement names the schema: pg_catalog is searched first, and could
      # have a type of that name.
      #
      # @param domain [Hash] Domain metadata with :name, :schema, :base_type and optional :collation,
      #   :default, :not_null, :not_null_constraint (its name, unless it is the default one) and
      #   :constraints (array of :name, :definition, :validated)
      # @return [String] SQL statement(s)
      def generate(domain)
        schema, name = domain.values_at(:schema, :name)
        not_valid, valid = Array(domain[:constraints]).partition { |constraint| constraint[:validated] == false }

        # NOTE: PostgreSQL does not support IF NOT EXISTS for domains
        parts = ["CREATE DOMAIN #{qualified_identifier(schema, name)} AS #{domain[:base_type]}"]
        parts << "COLLATE #{domain[:collation]}" if domain[:collation]
        parts << "DEFAULT #{domain[:default]}" if domain[:default]
        parts << not_null(domain) if domain[:not_null]
        parts.concat(valid.map { |constraint| constraint_clause(constraint) })

        additions = not_valid.map do |constraint|
          "ALTER DOMAIN #{quote_identifier(schema)}.#{quote_identifier(name)} ADD #{constraint_clause(constraint)};"
        end
        ["#{parts.join(' ')};", *additions].join("\n")
      end

      private

      def not_null(domain)
        return 'NOT NULL' unless domain[:not_null_constraint]

        "CONSTRAINT #{quote_identifier(domain[:not_null_constraint])} NOT NULL"
      end

      def constraint_clause(constraint)
        "CONSTRAINT #{quote_identifier(constraint[:name])} #{constraint[:definition]}"
      end
    end
  end
end
