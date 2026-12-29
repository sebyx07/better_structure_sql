# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # SQL as PostgreSQL's deparse functions (pg_get_viewdef, pg_get_expr, ...) print it
      module Deparse
        # A quote is doubled in E'...' strings as well, a backslash never escapes one
        STRING = /'(?:[^']|'')*+'/
        QUOTED_NAME = /"(?:[^"]|"")*+"/

        NUMBER = /\d+(?:\.\d+)?/
        TYPE_NAME = /
          (?:#{QUOTED_NAME}|\w+)(?:\.(?:#{QUOTED_NAME}|\w+))?(?:\ varying|\ precision)?(?:\(\d+(?:,\d+)?\))?(?:\ with(?:out)?\ time\ zone)?
        /x

        # Defines "nested": brackets of either kind and all they hold, and
        # "scalar": an array element whose text alone shows that it is no array. A column, a function call or
        # a subquery may return one, and int2vector and oidvector are arrays by another name.
        SCALAR = /
          (?<nested>[(\[](?:[^'"()\[\]]|#{STRING}|#{QUOTED_NAME}|\g<nested>)*+[)\]]){0}
          (?<scalar>#{NUMBER} | \(-\ #{NUMBER}\) | (?:E?#{STRING}|NULL|\g<nested>)::(?!(?:int2|oid)vector\b)#{TYPE_NAME}){0}
        /x

        # The next parenthesis does not hold the arguments of a function
        NO_CALL = /(?<![\w"])/

        # Strings, quoted names and function bodies come first: they match as they are, so nothing inside them does
        RESPELLED = /
          #{SCALAR}
          #{STRING} | #{QUOTED_NAME} | \$(?<tag>\w*)\$.*?\$\k<tag>\$ |
          #{NO_CALL}\(ARRAY\[(?<elements>\g<scalar>(?:,\ \g<scalar>)*+)\]\)::(?<type>#{TYPE_NAME})\[\] |
          #{NO_CALL}\(-\ (?<number>#{NUMBER})\) |
          (?<values>\(VALUES\ ) |
          (?<unconditional>\ ON\ TRUE\b)
        /mx
        ELEMENT = /#{SCALAR}\g<scalar>/

        # A CASE stands on a line of its own, also after AND and OR
        CONDITION_TOKEN = /(#{STRING}|#{QUOTED_NAME}|\$(\w*)\$.*?\$\2\$|[()]| (?:AND|OR)\s+|(?:[^'"$() ]| (?!(?:AND|OR)\s))++|.)/m

        MAX_INTEGER = (2**31) - 1

        private_constant :STRING, :QUOTED_NAME, :NUMBER, :TYPE_NAME, :SCALAR, :NO_CALL, :RESPELLED, :ELEMENT, :CONDITION_TOKEN, :MAX_INTEGER

        private

        # Rewrites deparsed SQL the way PostgreSQL prints it after a reload
        #
        # Some spellings change when they are parsed again, so the dump of a reloaded database would differ
        # from the dump it was loaded from. PostgreSQL parses both spellings to the same expression:
        #   - status IN ('a', 'b') on a varchar column, or IN (1, 2) on a numeric one: the cast of an array
        #     becomes a cast of each element, (ARRAY[1, 2])::numeric[] => ARRAY[(1)::numeric, (2)::numeric]
        #   - x BETWEEN 1 AND 2 AND y: a condition that starts with one of the same operator is flattened,
        #     (((x >= 1) AND (x <= 2)) AND y) => ((x >= 1) AND (x <= 2) AND y)
        #   - -1::integer: the minus becomes part of the constant, (- 1) => '-1'::integer. Zero has none: (- 0) => 0
        #   - CREATE VIEW v (x) AS VALUES (1): the list becomes a subquery, (VALUES (1)) => ( VALUES (1))
        #   - a NATURAL LEFT JOIN b without a column in common: the join gets a condition, ON TRUE => ON (true)
        # Everything else stays as the server printed it, and so does an array that may hold other arrays: its
        # cast reaches them as a cast to an array, which the text does not show. A spelling that is left alone
        # changes once in a dump. One that is rewritten wrongly changes what the loaded schema does.
        #
        # @param sql [String, nil] Deparsed expression or statement, not pretty-printed (that leaves out parentheses)
        # @yieldreturn [String] What the text belongs to, for the error, when the text does not say it
        # @return [String, nil] SQL with the same meaning
        # @raise [IntrospectionError] If the text is not valid in its encoding
        def stable_sql(sql)
          unless sql.nil? || sql.valid_encoding?
            raise IntrospectionError, "PostgreSQL returned invalid text#{" for #{yield}" if block_given?}: #{sql.scrub('?')}. " \
                                      'PostgreSQL 14 keeps only the first byte of a "char" value that is not ASCII. Replace the value'
          end

          sql = sql.gsub(RESPELLED) { respell(Regexp.last_match) } if sql&.match?(/\((?:ARRAY\[|- \d|VALUES )| ON TRUE\b/)
          sql = flatten_conditions(sql) if sql&.include?('((') && sql.match?(/ (AND|OR)\s.* \1\s/m)
          sql
        end

        def respell(match)
          if match[:elements]
            "ARRAY[#{match[:elements].gsub(ELEMENT) { |element| "(#{stable_sql(element)})::#{match[:type]}" }}]"
          elsif match[:number]
            negated_constant(match[:number]) || match[0]
          elsif match[:values]
            '( VALUES '
          else
            match[:unconditional] ? ' ON (true)' : match[0]
          end
        end

        # An unquoted number is an integer or has a decimal point, larger ones are printed with their type
        def negated_constant(number)
          return number if number.match?(/\A[0.]+\z/)
          return "'-#{number}'::numeric" if number.include?('.')

          "'-#{number}'::integer" if number.to_i <= MAX_INTEGER
        end

        # ((a AND b) AND c) => (a AND b AND c)
        def flatten_conditions(sql)
          tokens = sql.scan(CONDITION_TOKEN).map(&:first)
          groups = []
          tokens.each_with_index do |token, index|
            case token
            when '(' then groups << { from: index }
            when /\A (AND|OR)\s/
              groups.last&.merge!(operator: Regexp.last_match(1)) { |_, first, other| first == other ? first : :mixed }
            when ')'
              group = groups.pop&.merge(to: index) || next
              first = group[:first]
              tokens[first[:from]] = tokens[first[:to]] = '' if first && continued?(tokens, first, group)
              groups.last[:first] = group if groups.any? && groups.last[:from] + 1 == group[:from]
            end
          end
          tokens.join
        end

        # Whether the condition a group starts with goes on with its own operator
        def continued?(tokens, first, group)
          first[:operator] && first[:operator] == group[:operator] && tokens[first[:to] + 1].strip == first[:operator]
        end
      end
    end
  end
end
