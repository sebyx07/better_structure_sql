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
      #   :default, :copies_default (it has none, but CREATE DOMAIN would copy the one of its base type),
      #   :not_null, :not_null_constraint (its name, unless it is the default one) and
      #   :constraints (array of :name, :definition, :validated),
      #   and :exists (an earlier statement creates the domain: only :default and :constraints are written)
      # @return [String] SQL statement(s)
      def generate(domain)
        added, created = Array(domain[:constraints]).partition { |constraint| domain[:exists] || constraint[:validated] == false }
        changes = added.map { |constraint| "ADD #{constraint_clause(constraint)}" }
        changes.unshift("SET DEFAULT #{domain[:default]}") if domain[:exists] && domain[:default]
        changes.unshift('DROP DEFAULT') if domain[:copies_default]
        alter = "ALTER DOMAIN #{domain.values_at(:schema, :name).map { |name| quote_identifier(name) }.join('.')}"

        [*(create_domain(domain, created) unless domain[:exists]), *changes.map { |change| "#{alter} #{change};" }].join("\n")
      end

      private

      def create_domain(domain, constraints)
        # NOTE: PostgreSQL does not support IF NOT EXISTS for domains
        parts = ["CREATE DOMAIN #{qualified_identifier(domain[:schema], domain[:name])} AS #{domain[:base_type]}"]
        parts << "COLLATE #{domain[:collation]}" if domain[:collation]
        parts << "DEFAULT #{domain[:default]}" if domain[:default]
        parts << not_null(domain) if domain[:not_null]
        parts.concat(constraints.map { |constraint| constraint_clause(constraint) })

        "#{parts.join(' ')};"
      end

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
