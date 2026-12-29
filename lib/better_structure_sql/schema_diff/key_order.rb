# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The order of the keys in a MySQL table without a primary key
    #
    # The server takes the first unique key without nullable columns for it, and a dump has that one in front of the
    # others, which are sorted by name. Dumps before 1.0 sorted all of them, so theirs says nothing.
    module KeyOrder
      OBJECT_TYPE = 'key order'
      PRIMARY_KEY = /^\s*PRIMARY KEY \(/

      class << self
        # @param old_dump [ParsedDump]
        # @param new_dump [ParsedDump]
        # @param old_statements [Array<String>] Those to compare of the old dump, in its order
        # @param new_statements [Array<String>] Those of the new dump
        # @return [Array<Change>] One per table whose keys changed places; its SQL is the list of their names
        def changes(old_dump, new_dump, old_statements, new_statements)
          return [] unless [old_dump, new_dump].all? { |dump| InlineKeys.written_inside?(dump.sql) }

          TriggerOrder.moved(OBJECT_TYPE, orders(old_statements), orders(new_statements), :mysql)
        end

        private

        # @return [Hash<String, Array<String>>] Table without a primary key => names of its keys in dump order
        def orders(statements)
          keys = {}
          statements.each do |sql|
            if (index = InlineKeys::INDEX.match(sql))
              keys[index[:table]]&.push(ObjectKey.unquoted(index[:name]))
            elsif !sql.match?(PRIMARY_KEY) && (table = SessionBlock.inner(sql)[InlineKeys::TABLE, :name])
              keys[table] = []
            end
          end
          keys.transform_keys { |table| ObjectKey.of("CREATE TABLE #{table} (", :mysql).name }
        end
      end
    end
  end
end
