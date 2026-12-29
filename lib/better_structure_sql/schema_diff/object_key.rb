# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # Names the object a statement is about, so that it can be found in another dump
    #
    # Usable as a Hash key. Several statements may share a key (they are parts of the same
    # object). Plain Ruby: works without Rails and ActiveRecord.
    #
    # object_type: what it is ("table", "index", "foreign key", "comment", ...)
    # name:        its name, with the table for objects that belong to one ("index_users_on_email on users")
    #
    # @example
    #   ObjectKey.of('CREATE INDEX "i" ON public.users (email);', :postgresql)
    #   # => #<data ObjectKey object_type="index", name="i on users">
    ObjectKey = Data.define(:object_type, :name)

    # The patterns and rules behind {ObjectKey.of}
    class ObjectKey
      UNKNOWN = 'statement'
      MIGRATIONS = 'migration'

      SINGLE_QUOTED = /'(?:[^']++|'')*+'/
      QUOTED_IDENTIFIER = /"(?:[^"]++|"")*+"|`(?:[^`]++|``)*+`/
      DELIMITED_IDENTIFIER = /#{QUOTED_IDENTIFIER}|\[[^\]]+\]/
      PUBLIC_SCHEMA = /(?<![[:word:]$.])(?:public|"public"|`public`|\[public\])\./
      IDENTIFIER = /#{DELIMITED_IDENTIFIER}|[[:alpha:]_][[:word:]$]*/
      NAME = /#{IDENTIFIER}(?:\.#{IDENTIFIER})*/
      SQL_COMMENT = %r{--[^\n]*+|/\*.*?\*/}m

      # MySQL: `report user`@`%`, or CURRENT_USER
      ACCOUNT = /(?:#{QUOTED_IDENTIFIER}|#{SINGLE_QUOTED}|[^\s"`'])+/

      # What opens a {SessionBlock}: the object is the one after it
      SESSION_SETTINGS = /\ASET\s+@saved_[^;]*;\s*(?=\S)/i

      # The first words of a statement. MariaDB and SQLite keep the comments somebody wrote between them
      HEAD = /\A(?:CREATE|ALTER)\b(?:\s++|[\w=]++|#{SQL_COMMENT})*+/i

      OBJECT_TYPE = /
        MATERIALIZED\s+VIEW | EVENT\s+TRIGGER | FOREIGN\s+TABLE | FOREIGN\s+DATA\s+WRAPPER | ACCESS\s+METHOD |
        TEXT\s+SEARCH\s+(?:CONFIGURATION|DICTIONARY|PARSER|TEMPLATE) | OPERATOR\s+(?:CLASS|FAMILY) | PACKAGE\s+BODY | [[:alpha:]]+
      /xi

      CREATE = /
        \ACREATE\s+(?:OR\s+REPLACE\s+)?
        (?:ALGORITHM\s*=\s*\w+\s+)?(?:DEFINER\s*=\s*#{ACCOUNT}\s+)?(?:MATERIALIZED\s+(?=SQL\s|VIEW\s+`))?(?:SQL\s+SECURITY\s+\w+\s+)?
        (?:JSON\s+RELATIONAL\s+DUALITY\s+(?=VIEW\b))?
        (?:(?:TEMP|TEMPORARY|UNLOGGED|VIRTUAL|UNIQUE|FULLTEXT|SPATIAL|VECTOR|CONSTRAINT|RECURSIVE|DEFAULT|AGGREGATE(?=\s+FUNCTION\s))\s+)*
        (?<type>#{OBJECT_TYPE})\s+(?:CONCURRENTLY\s+)?(?:IF\s+NOT\s+EXISTS\s+)?(?<name>#{NAME})
      /xi

      # The table of an index, trigger, policy or rule: after the first ON outside quotes
      ON_TABLE = /\A(?:#{QUOTED_IDENTIFIER}|#{SQL_COMMENT}|[^"`])*?\bON\s+(?:ONLY\s+|(?:SELECT|INSERT|UPDATE|DELETE)\s+TO\s+)?(?<table>#{NAME})/i

      ARGUMENTS = /\A\s*(?<arguments>\((?:[^()'"]++|#{SINGLE_QUOTED}|#{QUOTED_IDENTIFIER}|\g<arguments>)*\))/
      ARGUMENT_DEFAULT = /
        \s+(?:DEFAULT\s|=)
        (?:[^,()\['"]++|#{SINGLE_QUOTED}|#{QUOTED_IDENTIFIER}|\[[^\]]*\]|(?<group>\((?:[^()'"]++|#{SINGLE_QUOTED}|#{QUOTED_IDENTIFIER}|\g<group>)*\)))*
      /xi

      ALTER = /\AALTER\s+(?<type>#{OBJECT_TYPE})\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?(?<name>#{NAME})\s+/i

      # What an ALTER statement sets => its clause. A part is named "part on object"
      ALTER_CLAUSES = {
        'foreign key' => /\AADD\s+CONSTRAINT\s+(?<part>#{IDENTIFIER})\s+FOREIGN\s+KEY/i,
        'constraint' => /\AADD\s+CONSTRAINT\s+(?<part>#{IDENTIFIER})/i,
        'trigger firing mode' => /\A(?:ENABLE|DISABLE)\s+(?:(?:ALWAYS|REPLICA)\s+)?TRIGGER\s+(?<part>#{IDENTIFIER})/i,
        'rule firing mode' => /\A(?:ENABLE|DISABLE)\s+(?:(?:ALWAYS|REPLICA)\s+)?RULE\s+(?<part>#{IDENTIFIER})/i,
        'partition' => /\AATTACH\s+PARTITION\s+(?<part>#{NAME})/i,
        'text search mapping' => /\AADD\s+MAPPING\s+FOR\s+(?<part>.+?)\s+WITH/im,
        'row level security' => /\A(?:ENABLE|DISABLE)\s+ROW\s+LEVEL\s+SECURITY/i,
        'forced row level security' => /\A(?:NO\s+)?FORCE\s+ROW\s+LEVEL\s+SECURITY/i,
        'sequence owner' => /\AOWNED\s+BY/i,
        'sequence type' => /\AAS\s/i
      }.freeze

      # A setting is named without its value: "orders.status STATISTICS". SET DEFAULT and DROP DEFAULT are the same one
      ALTER_SETTING = /
        \A(?:ALTER\s+(?:COLUMN\s+)?(?<column>#{IDENTIFIER}|\d+)\s+)?
        (?:SET\s+|DROP\s+(?=DEFAULT|NOT|IDENTITY|EXPRESSION)|ADD\s+GENERATED\s+(?:ALWAYS|BY\s+DEFAULT)\s+AS\s+|(?=REPLICA|CLUSTER))
        (?<setting>REPLICA\s+IDENTITY|NOT\s+NULL|\w+|(?=\())
      /xi

      MYSQL_TABLE_COMMENT = /\AALTER\s+TABLE\s+(?<name>#{NAME})\s+COMMENT\b/i
      COMMENT = /\ACOMMENT\s+ON\s+(?<type>#{OBJECT_TYPE})\s+(?<name>(?:#{QUOTED_IDENTIFIER}|[^"`])+?)\s+IS\s/i
      MIGRATIONS_INSERT = /\AINSERT\s+(?:IGNORE\s+)?INTO\s+(?<name>["`]?schema_migrations["`]?)[\s(]/i
      SETTING = /\ASET\s+(?:(?:SESSION|LOCAL|GLOBAL)\s+)?(?<name>@*[\w.]+)/i
      PRAGMA = /\APRAGMA\s+(?<name>[\w.]+)/i

      # @return [Boolean] Whether this is a statement about no known object, named by its whole text
      def unknown?
        object_type == UNKNOWN
      end

      # @return [Boolean] Whether this is an INSERT of schema_migrations versions
      def migrations?
        object_type == MIGRATIONS
      end

      # @param text [String] Name as a person types it: without the quotes it needs in SQL, the arguments of a
      #   routine or the table of an index. A name with a dot in it needs its quotes: a.b is b in the schema a.
      #   With quotes around it, it is the name as {.of} writes it
      # @return [Boolean] Whether the text names this object
      def named?(text)
        as_written = text.match?(/\A[^"]*\.[^"]*\z|\A"(?:[^"]|"")+"\z/)
        spellings = as_written ? [text] : [text, %("#{text.gsub('"', '""')}")]
        spellings.any? { |written| name == written || name.start_with?("#{written}(", "#{written} on ") }
      end

      class << self
        # @param sql [String] One statement, or a joined {SessionBlock}
        # @param dialect [Symbol] :postgresql, :mysql or :sqlite
        # @return [ObjectKey]
        def of(sql, dialect)
          sql = subject(sql)
          type, name = case sql
                       when CREATE then created(Regexp.last_match, dialect)
                       when MYSQL_TABLE_COMMENT then ['comment', "table #{readable(Regexp.last_match[:name])}"]
                       when ALTER then altered(Regexp.last_match)
                       when COMMENT then ['comment', "#{type_of(Regexp.last_match)} #{readable(Regexp.last_match[:name])}"]
                       when MIGRATIONS_INSERT then [MIGRATIONS, readable(Regexp.last_match[:name])]
                       when SETTING then ['setting', Regexp.last_match[:name]]
                       when PRAGMA then ['pragma', Regexp.last_match[:name]]
                       end
          type ? new(type, name) : new(UNKNOWN, one_line(sql))
        end

        # @param type [String] Object type
        # @param name [String] The name itself, without quotes
        # @return [ObjectKey] The one that {.of} gives for a statement which creates the object
        def for_name(type, name)
          new(type, readable(%("#{name.gsub('"', '""')}")))
        end

        # Takes a CREATE TRIGGER statement apart
        #
        # @param sql [String]
        # @return [Array(String, String, String), nil] Its name, what stands between that and the table (timing and
        #   events, without comments and quoted names), and the table; nil for any other statement
        def trigger(sql)
          match = CREATE.match(subject(sql))
          return unless match && type_of(match) == 'trigger'

          rest = match.post_match
          table = ON_TABLE.match(rest) or return
          header = rest[0...table.begin(:table)].gsub(/#{SQL_COMMENT}|#{QUOTED_IDENTIFIER}/o, ' ')
          [readable(match[:name]), header, readable(table[:table])]
        end

        # @param identifier [String] Name as written in SQL
        # @return [String] The name itself, without quotes
        def unquoted(identifier)
          return identifier unless identifier.start_with?('"', '`', '[')

          quote = identifier[0]
          identifier[1..-2].gsub(quote * 2, quote)
        end

        private

        # The statement that names the object, without what can stand before the name
        def subject(sql)
          sql.sub(SESSION_SETTINGS, '').sub(HEAD) { |head| head.gsub(SQL_COMMENT, ' ') }
        end

        def created(match, dialect)
          type = type_of(match)
          name = readable(match[:name])

          case type
          when 'function', 'procedure', 'aggregate' then name += signature(match.post_match) unless dialect == :mysql
          when 'index', 'trigger', 'policy', 'rule'
            table = match.post_match[ON_TABLE, :table]
            name += " on #{readable(table)}" if table
          end
          [type, name]
        end

        # Tells overloads apart. A changed default value is a change of the same function
        def signature(sql)
          arguments = sql[ARGUMENTS, :arguments].to_s
          "(#{readable(arguments[1..-2].to_s.gsub(ARGUMENT_DEFAULT, ''))})"
        end

        def altered(match)
          object = readable(match[:name])
          clause = match.post_match

          ALTER_CLAUSES.each do |type, pattern|
            found = pattern.match(clause) or next
            part = found[:part] if found.names.include?('part')
            return [type, part ? "#{readable(part)} on #{object}" : object]
          end

          found = ALTER_SETTING.match(clause) or return
          target = [object, found[:column] && readable(found[:column])].compact.join('.')
          setting = found[:setting].empty? ? 'OPTIONS' : one_line(found[:setting]).upcase
          ["#{type_of(match)} setting", "#{target} #{setting}"]
        end

        def type_of(match)
          one_line(match[:type]).downcase
        end

        # Drops the quotes no reader needs, writes the others one way, and drops the schema every dumped object lives in
        def readable(name)
          # One pass, so that a "public." within quotes stays: it is part of the name
          plain = name.gsub(/#{PUBLIC_SCHEMA}|#{DELIMITED_IDENTIFIER}/o) do |identifier|
            next '' if identifier.match?(/\A#{PUBLIC_SCHEMA}/o)

            bare = unquoted(identifier)
            bare.match?(/\A[[:word:]$]+\z/) ? bare : %("#{bare.gsub('"', '""')}")
          end
          one_line(plain)
        end

        def one_line(sql)
          sql.gsub(/\s+/, ' ').strip
        end
      end
    end
  end
end
