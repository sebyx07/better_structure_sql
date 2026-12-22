# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE VIEW statements, and the ALTER VIEW statements for the defaults of their columns
    class ViewGenerator < Base
      # Generates CREATE VIEW statement
      #
      # Views carrying their original CREATE VIEW statement (:sql, supplied by
      # the SQLite adapter) are emitted verbatim: SQLite has no CREATE OR
      # REPLACE VIEW, and replaying the stored statement keeps sqlite_master
      # identical after a load.
      #
      # @param view [Hash] View metadata with :definition and optional :options
      #   (PostgreSQL reloptions such as "check_option=local, security_barrier=true"),
      #   :column_defaults (:column and :default, PostgreSQL),
      #   :sql (original CREATE VIEW statement)
      #   and :exists (an earlier statement creates the view: only its :column_defaults are written)
      # @return [String] SQL statement(s)
      def generate(view)
        return "#{view[:sql]};" if view[:sql]

        name = qualified_identifier(view[:schema], view[:name])
        [*(create_view(name, view) unless view[:exists]), *column_defaults(name, view[:column_defaults])].join("\n")
      end

      private

      def create_view(name, view)
        definition = view[:definition].strip

        # Ensure definition ends with semicolon
        definition += ';' unless definition.end_with?(';')

        options = view[:options].present? ? " WITH (#{view[:options]})" : ''
        "CREATE OR REPLACE VIEW #{name}#{options} AS\n#{definition}"
      end

      # The values an INSERT into the view uses for the columns it leaves out
      def column_defaults(name, defaults)
        Array(defaults).map do |setting|
          "ALTER VIEW #{name} ALTER COLUMN #{quote_identifier(setting[:column])} SET DEFAULT #{setting[:default]};"
        end
      end
    end
  end
end
