# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # What a change can cost, when it is known to cost something
    #
    # label:  :destructive (loses data, or fails on the data there is) or :security (opens access to rows)
    # reason: short text, e.g. 'drops column "email"'
    #
    # Dropping what the schema alone recreates (an index, a constraint, a view, a function) is not
    # flagged. A dump cannot tell a rename from a drop, so a renamed table or column is flagged too.
    Risk = Data.define(:label, :reason) do
      # @return [String] e.g. "destructive: drops the table and its rows"
      def to_s
        "#{label}: #{reason}"
      end
    end

    # Rules behind {Change#risks}
    class Risk
      # Object type => risk of removing it
      REMOVED = {
        'table' => new(:destructive, 'drops the table and its rows'),
        'sequence' => new(:destructive, 'drops the sequence and its current value'),
        'policy' => new(:security, 'drops a row level security policy'),
        'row level security' => new(:security, 'switches row level security off'),
        'forced row level security' => new(:security, 'exempts the table owner from row level security')
      }.freeze

      # Whether the new condition lets more rows through cannot be told from its text
      CHANGED_POLICY = new(:security, 'changes who can see or write which rows')

      # A permissive one, the default: a row needs only one of them to be let through
      ADDED_POLICY = new(:security, 'adds a policy that lets more rows through')
      RESTRICTIVE = /\A(?:#{ObjectKey::QUOTED_IDENTIFIER}|[^"(])*\bAS\s+RESTRICTIVE\b/i

      SWITCHES_OFF = /\A[^"]*(?:#{ObjectKey::QUOTED_IDENTIFIER}[^"]*)*\b(?:DISABLE|NO\s+FORCE)\s+ROW\s/i
      # The list of values of a PostgreSQL enum
      ENUM = /\ACREATE\s+TYPE\s[^(]*\sAS\s+ENUM\s*\(.*\)/im

      class << self
        # @param change [Change]
        # @return [Array<Risk>] Empty when nothing is known
        def of(change)
          case change.action
          when :removed then [REMOVED[change.object_type]].compact
          when :changed then changed_risks(change)
          else change.object_type == 'policy' && !change.new_sql.match?(RESTRICTIVE) ? [ADDED_POLICY] : []
          end
        end

        private

        def changed_risks(change)
          case change.object_type
          when 'table' then column_risks(change)
          when 'type' then enum_risks(change)
          when 'policy' then [CHANGED_POLICY]
          when 'row level security', 'forced row level security' then [*(REMOVED[change.object_type] if change.new_sql.match?(SWITCHES_OFF))]
          else []
          end
        end

        def enum_risks(change)
          old_values, new_values = [change.old_sql, change.new_sql].map { |sql| sql[ENUM].to_s.scan(ObjectKey::SINGLE_QUOTED) }
          (old_values - new_values).map { |value| new(:destructive, "removes enum value #{value}") }
        end

        def column_risks(change)
          return [] if only_lines_added?(change)

          old_table, new_table = [change.old_sql, change.new_sql].map { |sql| Definition.new(sql, change.dialect) }
          # The columns of a partition, for one, are those of its parent: nothing to compare
          return [] if new_table.columns.empty? && !new_table.lists_columns?

          old_table.columns.flat_map { |key, column| column_reasons(column, new_table.columns[key], old_table, new_table, change.dialect) }
                   .map { |reason| new(:destructive, reason) }
        end

        # The usual change, told from the others without taking the tables apart: every column is still there as it was
        def only_lines_added?(change)
          old_lines, new_lines = [change.old_sql, change.new_sql].map { |sql| sql.split(/,?\n/) }
          (old_lines - new_lines).empty?
        end

        def column_reasons(old, new, old_table, new_table, dialect)
          return old_table.generated?(old) ? [] : ["drops column #{old.name}"] if new.nil?
          return [] if new.text == old.text
          return ["makes column #{old.name} a generated one: its values are lost"] if new_table.generated?(new) && !old_table.generated?(old)

          old_type = old_table.type_of(old)
          new_type = new_table.type_of(new)
          [
            ("drops the default of column #{old.name} and its sequence, with the current value" if old_table.serial?(old) && !new_table.serial?(new)),
            ("changes column #{old.name} from #{old_type} to #{new_type}" if TypeChange.lossy?(old_type, new_type, dialect)),
            ("makes column #{old.name} NOT NULL: fails if it holds a NULL" if new_table.not_null?(new) && !old_table.not_null?(old))
          ].compact
        end
      end
    end
  end
end
