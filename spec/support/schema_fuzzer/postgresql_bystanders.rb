# frozen_string_literal: true

require_relative 'model'

module SchemaFuzzer
  # What a dump does not contain, attached to what it does: another schema, temporary and foreign tables.
  # The target of the round trip never has them, so a dump that depends on them differs there.
  module PostgresqlBystanders
    # Name of the schema and of the foreign server
    ELSEWHERE = 'elsewhere'

    private

    def bystander
      relation = dice.pick(tables)
      add("CREATE SCHEMA IF NOT EXISTS #{ELSEWHERE}")
      case dice.between(1, 6)
      when 1..2 then add("CREATE TABLE #{bystander_name} (LIKE #{outside(relation)} INCLUDING ALL)")
      when 3 then bystander_heir(relation)
      when 4 then add("CREATE VIEW #{bystander_name} AS SELECT * FROM #{outside(relation)}")
      else bystander_sequence_user
      end
    end

    # Constraints and columns the table gets later reach it too
    def bystander_heir(relation)
      return add("CREATE TABLE #{bystander_name(ELSEWHERE)} PARTITION OF #{outside(relation)} DEFAULT") if relation.kind == :partitioned
      return if relation.kind == :partition
      return add("CREATE TABLE #{bystander_name} () INHERITS (#{outside(relation)})") if dice.chance(70)

      foreign_server
      add("CREATE FOREIGN TABLE #{quote(dice.name(:relation))} () INHERITS (#{outside(relation)}) SERVER #{ELSEWHERE}")
    end

    def bystander_sequence_user
      relation = dice.pick(tables.select { |candidate| serial_columns(candidate).any? })
      return unless relation

      column = dice.pick(serial_columns(relation))
      name = bystander_name.gsub('%', '%%')
      case dice.between(1, 4)
      when 1 then with_sequence(relation, column, "CREATE TABLE #{name} (id bigint DEFAULT nextval(%L))")
      when 2 then with_sequence(relation, column, "CREATE VIEW #{name} AS SELECT last_value FROM %s")
      when 3 then with_sequence(relation, column, "CREATE DOMAIN #{bystander_name(ELSEWHERE).gsub('%', '%%')} AS bigint DEFAULT nextval(%L)")
      else
        foreign_server
        with_sequence(relation, column, "CREATE FOREIGN TABLE #{escaped(dice.name(:relation))} (id bigint DEFAULT nextval(%L)) SERVER #{ELSEWHERE}")
      end
    end

    # A temporary table hides every type and relation of its name, also the built-in "trigger", so nothing else has this one
    def bystander_name(schema = dice.pick([ELSEWHERE, 'pg_temp']))
      "#{schema}.#{quote("bystander #{dice.name(:bystander)}".byteslice(0, Dice::MAX_IDENTIFIER_BYTES).scrub(''))}"
    end

    def outside(relation) = "public.#{quote(relation.name)}"

    def foreign_server
      @foreign_server ||= add("CREATE FOREIGN DATA WRAPPER #{ELSEWHERE}") && add("CREATE SERVER #{ELSEWHERE} FOREIGN DATA WRAPPER #{ELSEWHERE}")
    end
  end
end
