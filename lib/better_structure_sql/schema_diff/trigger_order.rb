# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The order in which triggers of the same table, timing and event fire
    #
    # MySQL fires them in the order they were created in, SQLite in the reverse, and neither writes it
    # into the statements: there the order of the dump is part of the schema. PostgreSQL fires by name.
    module TriggerOrder
      OBJECT_TYPE = 'trigger order'

      # Cheap to rule out: most statements are not about a trigger
      TRIGGER = /\A(?:SET\b[^;]*;\s*)?CREATE\b[^(]*?\bTRIGGER\b/i
      TIMING = /\b(?:BEFORE|AFTER|INSTEAD\s+OF)\b/i
      EVENT = /\b(?:INSERT|UPDATE|DELETE)\b/i

      class << self
        # @param old_statements [Array<String>] Every statement of the old dump, in its order
        # @param new_statements [Array<String>] Every statement of the new dump, in its order
        # @param dialect [Symbol]
        # @return [Array<Change>] One per table, timing and event whose triggers changed places; its SQL
        #   is the list of trigger names. Added and removed triggers alone change nothing here
        def changes(old_statements, new_statements, dialect)
          return [] if dialect == :postgresql

          moved(OBJECT_TYPE, *[old_statements, new_statements].map { |statements| orders(statements, dialect) }, dialect)
        end

        # @param object_type [String] Of the changes
        # @param old_orders [Hash<String, Array<String>>] What has an order => names in it
        # @param new_orders [Hash<String, Array<String>>]
        # @param dialect [Symbol]
        # @return [Array<Change>] One for each whose names, as far as both have them, changed places
        def moved(object_type, old_orders, new_orders, dialect)
          old_orders.filter_map do |name, old_names|
            new_names = new_orders.fetch(name, [])
            next if (old_names & new_names) == (new_names & old_names)

            Change.between(ObjectKey.new(object_type:, name:), old_names.join("\n"), new_names.join("\n"), dialect)
          end
        end

        private

        # @return [Hash<String, Array<String>>] "BEFORE INSERT on users" => trigger names in dump order
        def orders(statements, dialect)
          statements.grep(TRIGGER).each_with_object({}) do |sql, orders|
            name, header, table = ObjectKey.trigger(sql)
            next unless name

            table = table.downcase if dialect == :sqlite
            # SQLite's default
            timing = header[TIMING] || 'BEFORE'
            header.scan(EVENT).uniq.each { |event| (orders["#{timing} #{event}".upcase.concat(" on #{table}")] ||= []) << name }
          end
        end
      end
    end
  end
end
