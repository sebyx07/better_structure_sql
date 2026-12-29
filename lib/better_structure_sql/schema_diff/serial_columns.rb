# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The "bigserial", "serial" and "smallserial" columns of a PostgreSQL dump
    #
    # Dumps before 1.0 spell such a column out: CREATE SEQUENCE, a DEFAULT nextval(...) and ALTER SEQUENCE ...
    # OWNED BY. So does a later one when the sequence is not exactly the one a serial column creates.
    module SerialColumns
      # Type => the type of the column and of its sequence, and the largest value of that
      TYPES = { 'bigserial' => ['bigint', (2**63) - 1], 'serial' => ['integer', (2**31) - 1], 'smallserial' => ['smallint', (2**15) - 1] }.freeze

      TABLE = /\ACREATE\s+(?<unlogged>UNLOGGED\s+)?TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?(?<name>#{ObjectKey::QUOTED_IDENTIFIER})\s*\(/
      # NOT NULL is part of the type, unless its constraint has a name of its own
      COLUMN = /^(?<indent>\s*)(?<name>#{ObjectKey::QUOTED_IDENTIFIER}) (?<type>#{TYPES.keys.join('|')})\b(?<not_null> CONSTRAINT #{ObjectKey::QUOTED_IDENTIFIER} NOT NULL)?/
      SEQUENCE = /\ACREATE\s+(?<unlogged>UNLOGGED\s+)?SEQUENCE\s+(?:IF\s+NOT\s+EXISTS\s+)?(?<name>#{ObjectKey::QUOTED_IDENTIFIER})/

      # Names in PostgreSQL are at most this long
      MAX_NAME_BYTES = 63
      private_constant :MAX_NAME_BYTES

      class << self
        # Spells both dumps alike: a serial column of one is spelled out when the other one has its sequence
        #
        # @param dumps [Array(Array<String>, Array<String>)] Statements of two dumps
        # @param asked_for [String, nil] Name of a sequence to spell out in any case
        # @return [Array(Array<String>, Array<String>)]
        def spell_alike(*dumps, asked_for: nil)
          sequences = dumps.map { |statements| statements.filter_map { |sql| SEQUENCE.match(sql) }.to_h { |match| [ObjectKey.unquoted(match[:name]), match[:unlogged]] } }

          dumps.zip(sequences.reverse).map do |statements, others|
            next statements if others.empty? && asked_for.nil?

            spell_out(statements) { |sequence| { unlogged: others[sequence] } if others.key?(sequence) || sequence == asked_for }
          end
        end

        # @param statements [Array<String>]
        # @yieldparam sequence [String] Name of the sequence of a serial column
        # @yieldreturn [Hash, nil] Whether to spell the column out. unlogged: whether its sequence is, in an unlogged table
        # @return [Array<String>] The statements, and those that create the sequences
        def spell_out(statements)
          statements.flat_map do |sql|
            table = TABLE.match(sql) or next [sql]

            added = []
            spelled_out = sql.gsub(COLUMN) do |text|
              column = Regexp.last_match
              sequence = sequence_name(*[table, column].map { |match| ObjectKey.unquoted(match[:name]) })
              options = yield(sequence) or next text

              type, limit = TYPES.fetch(column[:type])
              quoted = %("#{sequence.gsub('"', '""')}")
              created = "CREATE #{'UNLOGGED ' if options[:unlogged] && table[:unlogged]}SEQUENCE IF NOT EXISTS #{quoted}"
              created += "\n  AS #{type}" unless type == 'bigint'
              added << "#{created}\n  START WITH 1\n  MINVALUE 1\n  MAXVALUE #{limit};"
              added << "ALTER SEQUENCE #{quoted} OWNED BY #{table[:name]}.#{column[:name]};"
              "#{column[:indent]}#{column[:name]} #{type}#{column[:not_null] || ' NOT NULL'} DEFAULT nextval(#{regclass(sequence)}::regclass)"
            end
            [spelled_out, *added]
          end
        end

        # The name the server gives the sequence (makeObjectName in the PostgreSQL source): of a long table and
        # a long column it cuts the longer one
        #
        # @param table [String] Its name, without quotes
        # @param column [String]
        # @return [String]
        def sequence_name(table, column)
          sizes = [table, column].map(&:bytesize)
          sizes[sizes.first > sizes.last ? 0 : 1] -= 1 while sizes.sum > MAX_NAME_BYTES - '__seq'.bytesize
          [table, column].zip(sizes).map { |name, size| name.byteslice(0, size).scrub('') }.push('seq').join('_')
        end

        private

        # As the server prints the constant
        def regclass(name)
          name = %("#{name.gsub('"', '""')}") unless name.match?(/\A[a-z_][a-z0-9_]*\z/)
          "'#{name.gsub("'", "''")}'"
        end
      end
    end
  end
end
