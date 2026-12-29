# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The indexes and foreign keys in the CREATE TABLE statements of a MySQL dump
    #
    # Dumps before 1.0 have a statement for most of them. Compared and merged, all of them are such statements:
    # a key has a name, and is an object like in the other databases.
    module InlineKeys
      NAME = ObjectKey::QUOTED_IDENTIFIER
      # Most tables of other dumps have none, and taking one apart is slow
      FOREIGN_KEY_LINE = /^\s*CONSTRAINT `(?:[^`]|``)*` FOREIGN KEY /
      CANDIDATE = /^\s*(?:[A-Z]+ )?KEY `|#{FOREIGN_KEY_LINE}/
      # What the header sets for foreign keys in tables, the first one always
      SETTINGS = %w[foreign_key_checks restrict_fk_on_non_standard_key].freeze
      TABLE = /\ACREATE TABLE (?:IF NOT EXISTS )?(?<name>#{NAME}) \(/
      INDEX = /\ACREATE (?<kind>[A-Z]+ )?INDEX (?<name>#{NAME}) ON (?<table>#{NAME}) (?<rest>.*);\z/m
      FOREIGN_KEY = /\AALTER TABLE #{NAME} ADD (?<element>CONSTRAINT #{NAME} FOREIGN KEY .*);\z/m
      INDEX_ELEMENT = /\A(?<kind>[A-Z]+ )?KEY (?<name>#{NAME}) (?<rest>.*)\z/m
      FOREIGN_KEY_ELEMENT = /\ACONSTRAINT #{NAME} FOREIGN KEY /

      class << self
        # @param sql [String] A statement, or a {SessionBlock}
        # @return [Array<String>] A table without its keys, and a statement for each. A foreign key without the session
        #   settings that only creating it needed. Any other statement as it is
        def take_out(sql)
          bare = SessionBlock.inner(sql)
          return [bare.match?(FOREIGN_KEY) ? bare : sql] unless bare.match?(CANDIDATE) && (table = bare[TABLE, :name])

          definition = Definition.new(sql, :mysql)
          keys, others = definition.elements.partition { |element| element.match?(INDEX_ELEMENT) || element.match?(FOREIGN_KEY_ELEMENT) }
          keys.empty? ? [sql] : [definition.with(others), *keys.map { |key| statement(key, table) }]
        end

        # @param dump [String]
        # @return [Boolean] Whether it has a foreign key in a table, and so needs {SETTINGS} in its header
        def foreign_keys?(dump) = dump.match?(FOREIGN_KEY_LINE)

        # @param dump [String]
        # @return [Boolean] Whether it is one from 1.0 on, which has every key in its table
        def written_inside?(dump) = dump.match?(/^SET #{SETTINGS.first}\b/)

        # @param sql [String] CREATE TABLE statement, or a {SessionBlock} with one
        # @param statements [Array<String>] CREATE INDEX statements of the table, then those of its foreign keys
        # @return [String] The table with these keys
        def put_back(sql, statements)
          definition = Definition.new(sql, :mysql)
          definition.with(definition.elements + statements.map { |statement| element(SessionBlock.inner(statement)) })
        end

        private

        def statement(element, table)
          index = INDEX_ELEMENT.match(element)
          index ? "CREATE #{index[:kind]}INDEX #{index[:name]} ON #{table} #{index[:rest]};" : "ALTER TABLE #{table} ADD #{element};"
        end

        def element(statement)
          index = INDEX.match(statement)
          index ? "#{index[:kind]}KEY #{index[:name]} #{index[:rest]}" : statement[FOREIGN_KEY, :element]
        end
      end
    end
  end
end
