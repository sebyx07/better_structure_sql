# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates ALTER TABLE statements for the defaults and checks that CREATE TABLE cannot contain,
    # because they call a function that needs the table to exist
    class TablePartGenerator < Base
      # @param part [Hash] :table with either :column and its :default (nil: none), or :constraint and its :definition
      # @return [String] ALTER TABLE statement
      def generate(part)
        change = if part[:constraint]
                   "ADD CONSTRAINT #{quote_identifier(part[:constraint])} #{part[:definition]}"
                 else
                   "ALTER COLUMN #{quote_identifier(part[:column])} #{part[:default] ? "SET DEFAULT #{part[:default]}" : 'DROP DEFAULT'}"
                 end
        "ALTER TABLE #{quote_identifier(part[:table])} #{change};"
      end
    end
  end
end
