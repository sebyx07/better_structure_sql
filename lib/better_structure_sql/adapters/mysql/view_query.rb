# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # The query of a view as the server prints it, and where it names the dumped database
      #
      # Both servers keep the database a statement names before a function. MariaDB writes it before
      # sequences, and before every table and column of a view that also reads JSON_TABLE or another
      # database; information_schema has it in every view. In any other place, `a`.`b` is a column b of a
      # table or alias a, even one named like the database: also after the FROM of EXTRACT(YEAR FROM ...)
      # and TRIM(... FROM ...), whose parentheses hold no SELECT, and after SELECT STRAIGHT_JOIN.
      class ViewQuery
        # A name of two parts at least (what stands before it, its first two parts, what follows them), and
        # what the meaning of a FROM or STRAIGHT_JOIN depends on. Strings and other names are only skipped.
        TOKEN = /
          (?<before>(?<![\w`])(?:(?<join>from|(?:straight_)?join)|nextval|lastval|setval)\s*(?<opened>(?:\(\s*)*))?
          (?<database>#{TableDefinition::IDENTIFIER})\.(?<name>#{TableDefinition::IDENTIFIER})(?<more>[.(])? |
          #{TableDefinition::STRING} | #{TableDefinition::IDENTIFIER} | (?<![\w`])select(?:\ straight_join)?(?!\w) | [()]
        /xi

        # Conditions "x is not null" at the end of a list, more than once. The outer parentheses go when one is left.
        REPEATED_CONDITIONS = /
          (?<opening>\()?
          (?<conditions>(?<condition>\((?:(?!\ is\ not\ null\))(?:[^()'`]|#{TableDefinition::STRING}|#{TableDefinition::IDENTIFIER}|#{TableDefinition::GROUP}))++
            \ is\ not\ null\))(?:\ and\ \g<condition>)*?)
          (?:\ and\ \k<conditions>)+\)
        /x
        private_constant :REPEATED_CONDITIONS

        # @return [String] The query without the database, or the view would go on reading that one
        #   wherever the dump is loaded
        attr_reader :sql

        # @return [Array<String>] Relations of the database the query reads
        attr_reader :relations

        # @param query [String] Text from SHOW CREATE VIEW or information_schema.VIEWS
        # @param database [String] Quoted name of the dumped database
        def initialize(query, database)
          @database = database
          @relations = []
          @selects = [false] # for each open parenthesis: whether a SELECT stands in it
          @sql = without_repetition(query.gsub(TOKEN) { read(Regexp.last_match) })
        end

        private

        # MySQL 9 adds conditions to the right side of INTERSECT and EXCEPT when a view is created, and adds them again
        # when its text is loaded: the view would grow with every dump and load
        def without_repetition(sql)
          return sql unless sql.match?(/ (?:intersect|except) /)

          sql.gsub(REPEATED_CONDITIONS) do
            opening, conditions, condition = Regexp.last_match.values_at(:opening, :conditions, :condition)
            opening && conditions == condition ? conditions : "#{opening}#{conditions})"
          end
        end

        # @param token [MatchData] Match of {TOKEN}
        # @return [String] Its text without the database
        def read(token)
          object = token[:before] && (@selects.last || !token[:before].match?(/\Afrom/i))
          follow_parentheses(token)
          return token[0] unless token[:database] == @database && (object || token[:more])

          @relations << token[:name][1..-2].gsub('``', '`') if object && token[:join]
          "#{token[:before]}#{token[:name]}#{token[:more]}"
        end

        def follow_parentheses(token)
          case token[0]
          when ')' then @selects.pop
          when /\Aselect/i then @selects[-1] = true
          when '(' then @selects << false
          else "#{token[:opened]}#{token[:more]}".count('(').times { @selects << false }
          end
        end
      end
    end
  end
end
