# frozen_string_literal: true

require_relative 'model'

module SchemaFuzzer
  # Serial columns, and what makes their sequence another one than PostgreSQL creates for them
  module PostgresqlSerials
    SERIAL_TYPES = %w[bigserial bigserial serial smallserial].freeze
    SEQUENCE_CHANGES = ['START 5', 'INCREMENT 2', 'MINVALUE -3', 'MAXVALUE 99', 'CACHE 7', 'CYCLE', 'AS bigint', 'AS integer', 'OWNED BY NONE'].freeze

    private

    def serial_table
      name = dice.name(:relation)
      columns = Array.new(dice.between(1, 2)) { Column.new(dice.name(name), dice.pick(SERIAL_TYPES), :number) }
      # The name the first sequence would get, when nothing has to be cut
      add("CREATE SEQUENCE #{quote("#{name}_#{columns.first.name}_seq")}") if dice.chance(15)
      parts = columns.map { |column| "#{quote(column.name)} #{column.type}#{" #{not_null_option(name)}" if dice.chance(20)}" }
      parts << "PRIMARY KEY (#{quote(columns.first.name)})" if dice.chance(60)
      return unless add("CREATE #{'UNLOGGED ' if dice.chance(10)}TABLE #{quote(name)} (\n  ", parts, "\n)")

      register(name, :table, columns, parts.last.start_with?('PRIMARY') ? [columns.first(1)] : [])
    end

    def serial_change
      relation = dice.pick(relations(:table, :table, :partitioned).select { |candidate| serial_columns(candidate).any? })
      return unless relation

      column = dice.pick(serial_columns(relation))
      case dice.between(1, 100)
      when 1..45 then with_sequence(relation, column, "ALTER SEQUENCE %s #{dice.pick(SEQUENCE_CHANGES)}")
      when 46..52 then with_sequence(relation, column, 'ALTER SEQUENCE %s SET UNLOGGED') if since?(15)
      when 53..60 then with_sequence(relation, column, "ALTER SEQUENCE %s RENAME TO #{escaped(dice.name(:relation))}")
      when 61..72 then change_serial_column(relation, column)
      else use_sequence(relation, column)
      end
    end

    def serial_columns(relation) = relation.columns.select { |column| column.type.end_with?('serial') }

    def change_serial_column(relation, column)
      changes = ['DROP DEFAULT', 'TYPE bigint', "SET DEFAULT #{dice.between(1, 9)}"]
      changes << 'DROP NOT NULL' if relation.keys.flatten.exclude?(column)
      add("ALTER TABLE #{quote(relation.name)} ALTER COLUMN #{quote(column.name)} #{dice.pick(changes)}")
    end

    # Something else that needs the sequence, or belongs to its column, under a name that sorts before or after the one of its table
    def use_sequence(relation, column)
      name = dice.name(:relation)
      case dice.between(@row_types.include?(relation) ? 2 : 1, 6)
      when 1 then with_sequence(relation, column, "ALTER TABLE #{escaped(relation.name)} ADD COLUMN #{escaped(dice.name(relation.name))} bigint DEFAULT nextval(%L)")
      when 2 then with_sequence(relation, column, "CREATE TABLE #{escaped(name)} (id bigint DEFAULT nextval(%L))")
      when 3 then with_sequence(relation, column, "CREATE VIEW #{escaped(name)} AS SELECT last_value FROM %s")
      when 4 then with_sequence(relation, column, "CREATE FUNCTION public.#{escaped(dice.name(:routine))}() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT nextval(%L); END")
      when 5 then add("CREATE SEQUENCE #{quote(name)} OWNED BY #{quote(relation.name)}.#{quote(column.name)}")
      else add("CREATE TABLE #{quote(name)} (LIKE #{quote(relation.name)} INCLUDING ALL)")
      end
    end

    # The server chose the name of the sequence, and it may have another one by now
    #
    # @param statement [String] Template of format() with one %s or %L for the sequence
    def with_sequence(relation, column, statement)
      sequence = "pg_get_serial_sequence(#{plain_literal(quote(relation.name))}, #{plain_literal(column.name)})"
      # Without an owner there is no name any more, and nothing to do
      add("DO #{dollar_quote("BEGIN IF #{sequence} IS NOT NULL THEN EXECUTE format(#{plain_literal(statement)}, #{sequence}); END IF; END ")}")
    end

    def escaped(name) = quote(name).gsub('%', '%%')
  end
end
