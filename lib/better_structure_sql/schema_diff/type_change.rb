# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # Tells whether a column type changed to one that cannot hold every value of the old one
    #
    # Only what this table knows: whole numbers with a smaller range, shorter strings, binaries
    # and bit strings, fewer numeric digits, numbers that lost their sign, fewer fractional seconds,
    # enums and sets that lost a value, conversions that round or cut, and those between a uuid and a
    # number or a date, which no database has. Any other change is not judged.
    module TypeChange
      INTEGER_BITS = { 'tinyint' => 8, 'smallint' => 16, 'mediumint' => 24, 'integer' => 32, 'bigint' => 64 }.freeze

      # Types of the same family hold the same kind of value; the number is their MySQL capacity without a length
      STRINGS = { 'char' => 1, 'varchar' => nil, 'tinytext' => 255, 'text' => 65_535, 'mediumtext' => 16_777_215, 'longtext' => 4_294_967_295 }.freeze
      BINARIES = { 'binary' => 1, 'varbinary' => nil, 'tinyblob' => 255, 'blob' => 65_535, 'mediumblob' => 16_777_215, 'longblob' => 4_294_967_295 }.freeze
      BITS = { 'bit' => 1, 'bit varying' => nil }.freeze
      SIZED_FAMILIES = [STRINGS, BINARIES, BITS].freeze

      TIMES = %w[timestamp timestamptz datetime time].freeze
      # Decimal digits a float gives back as they were
      FLOAT_DIGITS = { 'double' => 15, 'real' => 6, 'float' => 6 }.freeze

      # Old type => new types that round or cut its values, whatever its arguments
      LOSSY = {
        'double' => %w[real float] + INTEGER_BITS.keys,
        'real' => INTEGER_BITS.keys,
        'float' => INTEGER_BITS.keys,
        'timestamp' => %w[date time],
        'timestamptz' => %w[date time],
        'datetime' => %w[date time]
      }.freeze

      ALIASES = {
        'character varying' => 'varchar', 'character' => 'char', 'int' => 'integer', 'decimal' => 'numeric',
        'double precision' => 'double', 'timestamp without time zone' => 'timestamp',
        'timestamp with time zone' => 'timestamptz', 'time without time zone' => 'time',
        'bigserial' => 'bigint', 'serial' => 'integer', 'smallserial' => 'smallint'
      }.freeze

      # What no uuid can be converted to or from
      NEVER_UUID = [*INTEGER_BITS.keys, *FLOAT_DIGITS.keys, *TIMES, 'numeric', 'date', 'boolean'].freeze

      # A type without its arguments, and the arguments
      Type = Data.define(:name, :numbers, :values, :unsigned)

      class << self
        # @param old_type [String] Type as written in the dump, e.g. "varchar(50)"
        # @param new_type [String]
        # @param dialect [Symbol] SQLite does not enforce column types: none of its changes loses data
        # @return [Boolean]
        def lossy?(old_type, new_type, dialect)
          return false if old_type == new_type || dialect == :sqlite
          return lossy?(old_type.delete_suffix('[]'), new_type.delete_suffix('[]'), dialect) if [old_type, new_type].all? { |type| type.end_with?('[]') }

          old, new = [old_type, new_type].map { |type| parse(type, dialect) }
          LOSSY[old.name]&.include?(new.name) || unrelated?(old, new) || loses_sign?(old, new) || smaller?(old, new, dialect)
        end

        private

        def parse(type, dialect)
          arguments = type[/\((.*)\)/m, 1].to_s
          words = type.sub(/\(.*\)/m, '').gsub(/\s+/, ' ')
          name = words.sub(/ unsigned\b.*/, '').strip
          Type.new(name: ALIASES.fetch(name, name), numbers: arguments.scan(/-?\d+/).map(&:to_i),
                   values: arguments.scan(Definition::PATTERNS.fetch(dialect).string), unsigned: words.include?(' unsigned'))
        end

        def unrelated?(old, new)
          [[old, new], [new, old]].any? { |type, other| type.name == 'uuid' && NEVER_UUID.include?(other.name) }
        end

        def loses_sign?(old, new)
          new.unsigned && !old.unsigned && (old.name == 'numeric' || FLOAT_DIGITS.key?(old.name) || INTEGER_BITS.key?(old.name))
        end

        # Whether the new type holds the same kind of value, but not all of the old ones
        def smaller?(old, new, dialect)
          return outside?(old, new) if INTEGER_BITS.key?(new.name) && (INTEGER_BITS.key?(old.name) || old.name == 'numeric')
          return old.numbers.empty? || old.numbers.first > FLOAT_DIGITS.fetch(new.name) if old.name == 'numeric' && FLOAT_DIGITS.key?(new.name)

          family = SIZED_FAMILIES.find { |types| types.key?(old.name) && types.key?(new.name) }
          return size(new, family, dialect) < size(old, family, dialect) if family
          return false unless old.name == new.name

          case new.name
          when 'numeric' then fewer_digits?(old.numbers, new.numbers)
          when *TIMES then precision(new, dialect) < precision(old, dialect)
          when 'enum', 'set' then (old.values - new.values).any?
          else false
          end
        end

        # Whether an integer type cannot hold every value of the old one
        def outside?(old, new)
          values = whole_numbers(old)
          values.nil? || !whole_numbers(new).cover?(values)
        end

        # @return [Range, nil] nil for a numeric with a fraction, or without limits
        def whole_numbers(type)
          if type.name == 'numeric'
            precision, scale = type.numbers
            return if precision.nil? || scale.to_i.positive?

            largest = ((10**precision) - 1) * (10**-scale.to_i)
            type.unsigned ? 0..largest : -largest..largest
          else
            bits = INTEGER_BITS.fetch(type.name)
            type.unsigned ? 0..((2**bits) - 1) : -(2**(bits - 1))..((2**(bits - 1)) - 1)
          end
        end

        def size(type, family, dialect)
          return type.numbers.first if type.numbers.any?

          dialect == :mysql || type.name.match?(/\A(?:char|bit)\z/) ? family.fetch(type.name) : Float::INFINITY
        end

        def fewer_digits?(old, new)
          return false if new.empty?
          return true if old.empty?

          old_scale, new_scale = [old, new].map { |numbers| numbers.fetch(1, 0) }
          new_scale < old_scale || new.first - new_scale < old.first - old_scale
        end

        # Fractional digits of the seconds
        def precision(type, dialect)
          type.numbers.first || (dialect == :mysql ? 0 : 6)
        end
      end
    end
  end
end
