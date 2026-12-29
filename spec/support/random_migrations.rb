# frozen_string_literal: true

# Random migrations for whatever is in a PostgreSQL database: names, columns and types come from its catalog.
# The same seed gives the same migrations for the same schema
class RandomMigrations
  WORDS = %w[user users account accounts order orders item items status email name kind note city tag tags state amount code].freeze
  TYPES = ['integer', 'bigint', 'text', 'varchar(50)', 'numeric(10,2)', 'boolean', 'date', 'timestamp(6)', 'jsonb', 'uuid'].freeze
  DEFAULTS = {
    'integer' => '1', 'bigint' => '2', 'text' => "'new'", 'varchar(50)' => "'a, (b'", 'numeric(10,2)' => '0', 'boolean' => 'false', 'date' => "'2026-01-01'",
    'timestamp(6)' => 'now()', 'jsonb' => "'{}'", 'uuid' => 'gen_random_uuid()'
  }.freeze

  # Kind of change => weight
  CHANGES = {
    create_table: 8, partitioned_table: 2, partition: 4, detach_partition: 1, child_table: 1, rename_table: 3, drop_table: 3, storage: 1,
    add_column: 14, drop_column: 5, rename_column: 4, change_type: 3, change_default: 4, change_null: 4, replace_column: 1, identity: 1, generated: 1,
    default_from_function: 3, primary_key: 1, unique: 3, check: 4, exclusion: 1, reference: 6, rename_constraint: 1, drop_constraint: 3,
    index: 9, rename_index: 2, drop_index: 3, statistics: 1, view: 4, materialized_view: 2, replace_view: 2, rename_view: 1, drop_view: 2, rule: 1,
    function: 4, atomic_function: 3, trigger_function: 1, replace_function: 3, rename_function: 1, drop_function: 2,
    trigger: 3, trigger_mode: 1, rename_trigger: 1, drop_trigger: 1, sequence: 1, change_sequence: 1, own_sequence: 1, drop_sequence: 1,
    enum: 3, enum_value: 5, rename_enum_value: 1, composite: 1, change_composite: 1, domain: 1, change_domain: 1, rename_type: 1,
    comment: 6, policy: 3, change_policy: 1, drop_policy: 1, row_security: 2
  }.freeze
  POOL = CHANGES.flat_map { |change, weight| [change] * weight }.freeze

  # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
  # @param random [Random]
  # @param suffix [String] Of most new names, so that two branches seldom use the same
  # @param shared [Integer] Percentage of the names without it
  def initialize(connection, random, suffix:, shared:)
    @connection = connection
    @random = random
    @suffix = suffix
    @shared = shared
  end

  # Runs changes the database accepts, and leaves them there
  #
  # @return [Array<String>] Their SQL
  def run(count)
    Array.new(count * 12) { count }.each_with_object([]) do |_, accepted|
      break accepted if accepted.size == count

      sql = send(pick(POOL))
      accepted << sql if sql && accepted?(sql)
    end
  end

  private

  attr_reader :connection, :random

  def accepted?(sql)
    connection.transaction(requires_new: true) { connection.execute(sql) }
    true
  rescue ActiveRecord::StatementInvalid
    false
  end

  def pick(list) = list.empty? ? nil : list[random.rand(list.size)]

  def chance(percent) = random.rand(100) < percent

  def quote(name) = connection.quote_column_name(name)

  def new_name(prefix = nil)
    name = [prefix, pick(WORDS), (pick(WORDS) if chance(40))].compact.join('_')
    quote(chance(@shared) ? name : "#{name}_#{@suffix}#{random.rand(9)}")
  end

  # What the catalog has. Names come quoted, by name

  def rows(sql) = connection.select_rows(sql)

  def relations(kinds)
    connection.select_values(<<~SQL)
      SELECT quote_ident(relname) FROM pg_class
      WHERE relnamespace = 'public'::regnamespace AND relkind = ANY ('{#{kinds.chars.join(',')}}') AND relname <> 'schema_migrations' ORDER BY relname
    SQL
  end

  def table(kinds = 'rp') = pick(relations(kinds))

  # [name, type, whether it is NOT NULL, whether something else gives it its value]
  def columns(relation)
    rows(<<~SQL)
      SELECT quote_ident(attname), format_type(atttypid, atttypmod), attnotnull, attidentity::text || attgenerated::text <> '' FROM pg_attribute
      WHERE attrelid = #{connection.quote(relation)}::regclass AND attnum > 0 AND NOT attisdropped ORDER BY attnum
    SQL
  end

  def some_columns(relation, most) = columns(relation).sample(1 + random.rand(most), random:)

  # A table and one of its columns
  def table_column(kinds = 'rp', &condition)
    relation = table(kinds) or return
    column = pick(condition ? columns(relation).select(&condition) : columns(relation))
    [relation, *column] if column
  end

  def constraint(types)
    pick(rows(<<~SQL))
      SELECT quote_ident(conname), conrelid::regclass::text FROM pg_constraint
      WHERE connamespace = 'public'::regnamespace AND conrelid <> 0 AND contype = ANY ('{#{types.chars.join(',')}}') AND conrelid <> 'schema_migrations'::regclass ORDER BY 2, 1
    SQL
  end

  def index_name
    pick(connection.select_values(<<~SQL))
      SELECT indexrelid::regclass::text FROM pg_index JOIN pg_class ON pg_class.oid = indexrelid
      WHERE relnamespace = 'public'::regnamespace AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conindid = indexrelid) ORDER BY 1
    SQL
  end

  # [name with its arguments, result type]
  def routine(result = nil)
    routines = rows("SELECT oid::regprocedure::text, prorettype::regtype::text FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND prokind = 'f' ORDER BY 1")
    pick(result ? routines.select { |_, type| type == result } : routines)
  end

  def getter = pick([routine('integer')&.first].compact.select { |name| name.end_with?('()') })

  # [name, table]
  def trigger_name = pick(rows('SELECT quote_ident(tgname), tgrelid::regclass::text FROM pg_trigger WHERE NOT tgisinternal AND tgparentid = 0 ORDER BY 2, 1'))

  def policy_name = pick(rows('SELECT quote_ident(polname), polrelid::regclass::text FROM pg_policy ORDER BY 2, 1'))

  # d: domains, e: enums, c: composite types
  def type_name(kind)
    pick(connection.select_values(<<~SQL))
      SELECT pg_type.oid::regtype::text FROM pg_type LEFT JOIN pg_class ON pg_class.oid = typrelid
      WHERE typnamespace = 'public'::regnamespace AND typtype = '#{kind}' AND coalesce(relkind, 'c') = 'c' ORDER BY 1
    SQL
  end

  def label(type) = pick(connection.select_values("SELECT quote_literal(enumlabel) FROM pg_enum WHERE enumtypid = #{connection.quote(type)}::regtype ORDER BY enumsortorder"))

  # Parts of statements

  def new_type = (chance(12) && type_name('e')) || (chance(8) && type_name('d')) || pick(TYPES)

  def new_column
    type = new_type
    "#{new_name} #{type}#{" DEFAULT #{DEFAULTS[type]}" if DEFAULTS.key?(type) && chance(30)}#{' NOT NULL' if chance(30)}"
  end

  def condition(column, type)
    case type
    when 'integer', 'bigint', /numeric/ then "#{column} > #{random.rand(9)}"
    when 'text', /character/ then "#{column} <> '#{pick(WORDS)}'"
    else "#{column} IS NOT NULL"
    end
  end

  def query
    relation = table('rpvm') or return
    columns = some_columns(relation, 3)
    return if columns.empty?

    list = chance(15) ? "#{relation}.*" : columns.map { |name, *| "#{relation}.#{name}" }.join(', ')
    "SELECT #{list} FROM #{relation}#{" CROSS JOIN (SELECT count(*) AS total FROM #{table('rpvm')}) AS other" if chance(25)}#{" WHERE #{relation}.#{columns.first.first} IS NOT NULL" if chance(30)}"
  end

  def count_query
    relation, column = table_column('rpvm')
    column ? "SELECT count(#{column})::integer FROM #{relation}" : "SELECT #{random.rand(99)}"
  end

  # Changes: SQL, or nil when the schema has nothing they could be about

  def create_table
    key = pick(['bigserial', 'uuid DEFAULT gen_random_uuid()', 'bigint GENERATED ALWAYS AS IDENTITY'])
    "CREATE TABLE #{new_name} (id #{key} PRIMARY KEY, #{Array.new(1 + random.rand(4)) { new_column }.join(', ')})"
  end

  def partitioned_table = "CREATE TABLE #{new_name('log')} (id bigint NOT NULL, at date NOT NULL, #{new_column}) PARTITION BY #{pick(['RANGE (at)', 'LIST (id)', 'HASH (id)'])}"

  def partition
    parent = table('p') or return
    year = 2000 + random.rand(30)
    values = {
      'r' => "FROM ('#{year}-01-01') TO ('#{year + 1}-01-01')", 'l' => "IN (#{year})", 'h' => "WITH (MODULUS 16, REMAINDER #{year % 16})"
    }.fetch(connection.select_value("SELECT partstrat FROM pg_partitioned_table WHERE partrelid = #{connection.quote(parent)}::regclass"))
    "CREATE TABLE #{new_name('part')} PARTITION OF #{parent} #{chance(10) && values.start_with?('IN') ? 'DEFAULT' : "FOR VALUES #{values}"}"
  end

  def detach_partition
    child, parent = pick(rows("SELECT inhrelid::regclass::text, inhparent::regclass::text FROM pg_inherits JOIN pg_class ON oid = inhrelid WHERE relispartition AND relkind IN ('r', 'p') ORDER BY 1"))
    "ALTER TABLE #{parent} DETACH PARTITION #{child}" if child
  end

  def child_table = "CREATE TABLE #{new_name('sub')} (#{new_column}) INHERITS (#{table('r')})"

  def rename_table = "ALTER TABLE #{table} RENAME TO #{new_name}"

  def drop_table = "DROP TABLE #{table}#{' CASCADE' if chance(40)}"

  def storage = "ALTER TABLE #{table('r')} #{chance(70) ? "SET (fillfactor = #{50 + random.rand(50)})" : 'RESET (fillfactor)'}"

  def add_column = "ALTER TABLE #{table} ADD COLUMN #{new_column}"

  def drop_column = on_column { |column| "DROP COLUMN #{column}#{' CASCADE' if chance(30)}" }

  def rename_column = on_column { |column| "RENAME COLUMN #{column} TO #{new_name}" }

  def replace_column = on_column { |column| "DROP COLUMN #{column}, ADD COLUMN #{column} #{pick(TYPES)}" }

  def change_null = on_column { |column, _type, required| "ALTER COLUMN #{column} #{required ? 'DROP' : 'SET'} NOT NULL" }

  def change_default = on_column { |column, type| "ALTER COLUMN #{column} #{DEFAULTS.key?(type) && chance(70) ? "SET DEFAULT #{DEFAULTS[type]}" : 'DROP DEFAULT'}" }

  def change_type = on_column { |column| pick(TYPES).then { |type| "ALTER COLUMN #{column} DROP DEFAULT, ALTER COLUMN #{column} TYPE #{type} USING NULL::#{type}" } }

  def identity
    on_column('r') do |column, type, _required, generated|
      next unless %w[integer bigint].include?(type)

      "ALTER COLUMN #{column} #{generated ? pick(['DROP IDENTITY', 'SET INCREMENT BY 7']) : "SET NOT NULL, ALTER COLUMN #{column} ADD GENERATED BY DEFAULT AS IDENTITY"}"
    end
  end

  def generated = on_column('r') { |column, type| "ADD COLUMN #{new_name('gen')} numeric GENERATED ALWAYS AS (#{column} * 2) STORED" if type.match?(/int|numeric/) }

  def default_from_function = getter&.then { |function| "ALTER TABLE #{table} ADD COLUMN #{new_name} integer DEFAULT #{function}" }

  def on_column(kinds = 'rp')
    relation, *column = table_column(kinds)
    change = yield(*column) if relation
    "ALTER TABLE #{relation} #{change}" if change
  end

  def primary_key
    name, relation = constraint('p')
    "ALTER TABLE #{relation} DROP CONSTRAINT #{name}, ADD PRIMARY KEY (#{some_columns(relation, 2).map(&:first).join(', ')})" if name
  end

  def unique
    relation = table or return
    "ALTER TABLE #{relation} ADD #{"CONSTRAINT #{new_name('key')} " if chance(60)}UNIQUE (#{some_columns(relation, 2).map(&:first).join(', ')})"
  end

  def check = on_column { |column, type| "ADD CONSTRAINT #{new_name('check')} CHECK (#{condition(column, type)})" }

  def exclusion = on_column('r') { |column| "ADD CONSTRAINT #{new_name('exclude')} EXCLUDE USING btree (#{column} WITH =)" }

  def reference
    target, key, type = pick(rows(<<~SQL)) || return
      SELECT conrelid::regclass::text, quote_ident(attname), format_type(atttypid, atttypmod) FROM pg_constraint
      JOIN pg_attribute ON attrelid = conrelid AND attnum = conkey[1] WHERE contype = 'p' AND cardinality(conkey) = 1 AND conrelid <> 'schema_migrations'::regclass ORDER BY 1
    SQL
    relation, column = table_column { |_, other| other == type }
    return "ALTER TABLE #{table} ADD COLUMN #{new_name('ref')} #{type} REFERENCES #{target}" if column.nil? || chance(50)

    "ALTER TABLE #{relation} ADD CONSTRAINT #{new_name('fk')} FOREIGN KEY (#{column}) REFERENCES #{target}#{pick(['', ' ON DELETE CASCADE', " (#{key})"])}"
  end

  def rename_constraint = constraint('cufp')&.then { |name, relation| "ALTER TABLE #{relation} RENAME CONSTRAINT #{name} TO #{new_name('con')}" }

  def drop_constraint = constraint('cufx')&.then { |name, relation| "ALTER TABLE #{relation} DROP CONSTRAINT #{name}#{' CASCADE' if chance(20)}" }

  def index
    relation = table('rpm') or return
    columns = some_columns(relation, 2)
    name = "index_#{relation}_on_#{columns.map(&:first).join('_and_')}".delete('"')[0, 60]
    list = columns.map { |column, type| type == 'text' && chance(20) ? "lower(#{column})" : "#{column}#{' DESC' if chance(20)}" }.join(', ')
    "CREATE #{'UNIQUE ' if chance(20)}INDEX #{quote(name)} ON #{relation} (#{list})#{" WHERE #{condition(*columns.first.first(2))}" if chance(20) && columns.any?}"
  end

  def rename_index = index_name&.then { |name| "ALTER INDEX #{name} RENAME TO #{new_name('index')}" }

  def drop_index = index_name&.then { |name| "DROP INDEX #{name}" }

  def statistics = table&.then { |relation| "CREATE STATISTICS #{new_name('stats')} ON #{columns(relation).first(2).map(&:first).join(', ')} FROM #{relation}" }

  def view = "CREATE VIEW #{new_name('view')} AS #{query}"

  def materialized_view = "CREATE MATERIALIZED VIEW #{new_name('matview')} AS #{query}"

  def replace_view
    name = table('v') or return
    "CREATE OR REPLACE VIEW #{name} AS SELECT * FROM (#{connection.select_value("SELECT pg_get_viewdef('#{name}'::regclass)").delete_suffix(';')}) AS old LIMIT #{random.rand(99)}"
  end

  def rename_view = table('v')&.then { |name| "ALTER VIEW #{name} RENAME TO #{new_name('view')}" }

  def drop_view = chance(60) ? "DROP VIEW #{table('v')}#{' CASCADE' if chance(20)}" : "DROP MATERIALIZED VIEW #{table('m')}"

  def rule = "CREATE RULE #{new_name('rule')} AS ON DELETE TO #{table('r')} DO INSTEAD NOTHING"

  def function = "CREATE FUNCTION #{new_name('fn')}(#{pick(['', 'x integer', 'x text', 'x integer, y text', 'z integer'])}) RETURNS integer LANGUAGE sql #{pick(['', 'STABLE'])} AS $$ #{count_query} $$"

  # The server knows what this one reads
  def atomic_function = "CREATE FUNCTION #{new_name('atomic')}() RETURNS integer LANGUAGE sql BEGIN ATOMIC #{count_query}; END"

  def trigger_function = "CREATE FUNCTION #{new_name('on')}() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '#{random.rand(999)}'; RETURN NEW; END $$"

  def replace_function
    name, result = routine
    return if name.nil?
    return "CREATE OR REPLACE FUNCTION #{name} RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN OLD; END $$" if result == 'trigger'

    "CREATE OR REPLACE FUNCTION #{name} RETURNS integer LANGUAGE sql #{name.end_with?('()') && chance(50) ? "BEGIN ATOMIC #{count_query}; END" : "AS $$ #{count_query} $$"}"
  end

  def rename_function = routine&.then { |name, _| "ALTER FUNCTION #{name} RENAME TO #{new_name('fn')}" }

  def drop_function = routine&.then { |name, _| "DROP FUNCTION #{name}#{' CASCADE' if chance(30)}" }

  def trigger = routine('trigger')&.then { |name, _| "CREATE TRIGGER #{new_name('trigger')} #{pick(['BEFORE INSERT', 'AFTER UPDATE', 'BEFORE INSERT OR DELETE'])} ON #{table} FOR EACH ROW EXECUTE FUNCTION #{name}" }

  def trigger_mode = trigger_name&.then { |name, relation| "ALTER TABLE #{relation} #{pick(['DISABLE', 'ENABLE', 'ENABLE ALWAYS'])} TRIGGER #{name}" }

  def rename_trigger = trigger_name&.then { |name, relation| "ALTER TRIGGER #{name} ON #{relation} RENAME TO #{new_name('trigger')}" }

  def drop_trigger = trigger_name&.then { |name, relation| "DROP TRIGGER #{name} ON #{relation}" }

  def sequence = "CREATE SEQUENCE #{new_name('seq')} START #{1 + random.rand(99)}"

  def change_sequence = "ALTER SEQUENCE #{table('S')} INCREMENT BY #{1 + random.rand(9)}"

  def own_sequence = "ALTER SEQUENCE #{table('S')} OWNED BY #{chance(30) ? 'NONE' : table_column('r')&.first(2)&.join('.')}"

  def drop_sequence = "DROP SEQUENCE #{table('S')}#{' CASCADE' if chance(50)}"

  def enum = "CREATE TYPE #{new_name('enum')} AS ENUM (#{WORDS.sample(2 + random.rand(3), random:).map { |word| "'#{word}'" }.join(', ')})"

  def enum_value = type_name('e')&.then { |type| "ALTER TYPE #{type} ADD VALUE '#{pick(WORDS)} #{@suffix}'#{pick(['', " BEFORE #{label(type)}", " AFTER #{label(type)}"])}" }

  def rename_enum_value = type_name('e')&.then { |type| "ALTER TYPE #{type} RENAME VALUE #{label(type)} TO '#{pick(WORDS)} #{@suffix}'" }

  def composite = "CREATE TYPE #{new_name('pair')} AS (a integer, b text)"

  def change_composite = type_name('c')&.then { |type| "ALTER TYPE #{type} #{pick(["ADD ATTRIBUTE #{new_name} integer", 'DROP ATTRIBUTE a', 'ALTER ATTRIBUTE b TYPE varchar(9)'])} CASCADE" }

  def domain = "CREATE DOMAIN #{new_name('domain')} AS #{pick(%w[text integer])}#{' CHECK (VALUE IS NOT NULL)' if chance(50)}"

  def change_domain = type_name('d')&.then { |type| "ALTER DOMAIN #{type} #{pick(['SET NOT NULL', "SET DEFAULT '3'", "ADD CONSTRAINT #{new_name('check')} CHECK (VALUE::text <> '9')"])}" }

  def rename_type = type_name(pick(%w[e d c]))&.then { |type| "ALTER TYPE #{type} RENAME TO #{new_name('type')}" }

  def comment
    subject = [
      "TABLE #{table}", "COLUMN #{table_column&.first(2)&.join('.')}", "INDEX #{index_name}", "VIEW #{table('v')}", "FUNCTION #{routine&.first}",
      "TYPE #{type_name('e')}", "CONSTRAINT #{constraint('cuf')&.join(' ON ')}", "TRIGGER #{trigger_name&.join(' ON ')}"
    ]
    "COMMENT ON #{pick(subject)} IS #{chance(15) ? 'NULL' : "'#{pick(WORDS)}''s #{pick(WORDS)}; #{random.rand(99)}'"}"
  end

  def policy
    relation, column, type = table_column
    using = pick([condition(column, type), condition(column, type), "EXISTS (SELECT 1 FROM #{table})", *getter&.then { |function| "#{function} > 0" }]) if relation
    "CREATE POLICY #{new_name('policy')} ON #{relation} #{pick(['', 'AS RESTRICTIVE', 'FOR SELECT'])} USING (#{using})"
  end

  def change_policy = policy_name&.then { |name, relation| "ALTER POLICY #{name} ON #{relation} USING (#{condition(*pick(columns(relation)).first(2))})" }

  def drop_policy = policy_name&.then { |name, relation| "DROP POLICY #{name} ON #{relation}" }

  def row_security = "ALTER TABLE #{table} #{pick(['ENABLE', 'ENABLE', 'DISABLE', 'FORCE', 'NO FORCE'])} ROW LEVEL SECURITY"
end
