# frozen_string_literal: true

# A schema of any size, for bin/bench and spec/integration/query_budget_spec.rb.
#
# Deterministic: the same arguments always give the same statements, so timings and
# query counts of two runs are comparable. Shaped like a Rails app: bigserial keys,
# about ten columns, three indexes and two foreign keys per table, plus a smaller number
# of most other object types.
class SyntheticSchema
  COLUMNS = {
    postgresql: [
      'name varchar(255) NOT NULL', 'status integer DEFAULT 0 NOT NULL', 'amount numeric(10,2) DEFAULT 0.0', 'body text',
      "settings jsonb DEFAULT '{}'::jsonb NOT NULL", 'active boolean DEFAULT true NOT NULL', "tags text[] DEFAULT '{}'::text[]",
      'happened_at timestamp(6)', 'uid uuid DEFAULT gen_random_uuid()', "code varchar DEFAULT 'none'::character varying", 'score double precision'
    ],
    sqlite: [
      'name varchar(255) NOT NULL', 'status integer DEFAULT 0 NOT NULL', 'amount decimal(10,2) DEFAULT 0.0', 'body text',
      "settings json DEFAULT '{}' NOT NULL", 'active boolean DEFAULT 1 NOT NULL', 'happened_at datetime(6)', 'uid varchar(36)',
      "code varchar DEFAULT 'none'", 'score float'
    ]
  }.freeze

  # @param dialect [Symbol] :postgresql or :sqlite
  # @param tables [Integer] Number of tables
  # @param others [Integer] Number of objects of every other type
  def initialize(dialect:, tables:, others: [tables / 10, 1].max)
    @dialect = dialect
    @tables = tables
    @others = others
  end

  # @return [Array<String>] SQL statements in load order, without trailing semicolons
  def statements
    types = @dialect == :postgresql ? each_other(:type_statements) : []
    types + (1..@tables).flat_map { |number| table_statements(number) } + each_other(:"#{@dialect}_statements") + migration_statements
  end

  private

  def each_other(builder)
    (1..@others).flat_map { |number| send(builder, number) }
  end

  def table_statements(number)
    table = name('table', number)
    [create_table(table, number)] + index_statements(table) + foreign_key_statements(table, number)
  end

  def create_table(table, number)
    lines = [@dialect == :postgresql ? 'id bigserial PRIMARY KEY' : 'id integer PRIMARY KEY AUTOINCREMENT NOT NULL']
    lines += [*COLUMNS.fetch(@dialect).rotate(number).first(7), 'owner_id bigint NOT NULL', 'parent_id bigint', 'created_at timestamp(6) NOT NULL']
    lines += references(number).map { |column, target| "FOREIGN KEY (#{column}) REFERENCES #{target} (id)" } if @dialect == :sqlite
    lines << "CONSTRAINT #{table}_owner CHECK (owner_id > 0)"
    "CREATE TABLE #{table} (#{lines.join(', ')})"
  end

  def index_statements(table)
    [
      "CREATE INDEX index_#{table}_on_owner_id ON #{table} (owner_id)",
      "CREATE UNIQUE INDEX index_#{table}_on_parent_id_and_id ON #{table} (parent_id, id)",
      "CREATE INDEX index_#{table}_recent ON #{table} (created_at) WHERE parent_id IS NOT NULL"
    ]
  end

  # SQLite declares foreign keys inside CREATE TABLE
  def foreign_key_statements(table, number)
    return [] if @dialect == :sqlite

    references(number).map do |column, target|
      "ALTER TABLE #{table} ADD CONSTRAINT fk_#{table}_#{column} FOREIGN KEY (#{column}) REFERENCES #{target} (id) ON DELETE CASCADE"
    end
  end

  # Column => referenced table: an earlier one, and the table itself
  def references(number)
    { 'owner_id' => name('table', (number / 2) + 1), 'parent_id' => name('table', number) }
  end

  # Types and functions the tables could use: created before them
  def type_statements(number)
    status = name('status', number)
    [
      "CREATE TYPE #{status} AS ENUM ('draft', 'active', 'archived')",
      "CREATE TYPE #{name('pair', number)} AS (first text, second #{status})",
      "CREATE TYPE #{name('span', number)} AS RANGE (subtype = numeric)",
      "CREATE DOMAIN #{name('positive', number)} AS integer CONSTRAINT positive CHECK (VALUE > 0) CONSTRAINT small CHECK (VALUE < #{number + 100})",
      "CREATE COLLATION #{name('collation', number)} (provider = libc, locale = 'C')",
      "CREATE TEXT SEARCH CONFIGURATION #{name('search', number)} (COPY = pg_catalog.english)",
      "CREATE SEQUENCE #{name('sequence', number)} START #{number}",
      "CREATE FUNCTION #{name('function', number)}(value integer) RETURNS integer LANGUAGE sql IMMUTABLE AS $$ SELECT value + #{number} $$",
      "CREATE PROCEDURE #{name('procedure', number)}(value integer) LANGUAGE sql AS $$ SELECT value + #{number} $$",
      "CREATE AGGREGATE #{name('aggregate', number)}(integer) (SFUNC = int4pl, STYPE = integer)",
      "CREATE FUNCTION #{name('touch', number)}() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$"
    ]
  end

  def postgresql_statements(number)
    table = name('table', table_number(number))
    view = name('view', number)
    summary = name('summary', number)
    partitioned = name('partitioned', number)
    [
      view_statement(number),
      "CREATE MATERIALIZED VIEW #{summary} AS SELECT owner_id, count(*) AS total FROM #{table} GROUP BY owner_id",
      "CREATE UNIQUE INDEX index_#{summary} ON #{summary} (owner_id)",
      "CREATE TABLE #{partitioned} (id bigint NOT NULL, state #{name('status', number)}) PARTITION BY RANGE (id)",
      "CREATE TABLE #{partitioned}_first PARTITION OF #{partitioned} FOR VALUES FROM (0) TO (1000)",
      "CREATE TABLE #{name('child', number)} (extra text) INHERITS (#{table})",
      "CREATE FUNCTION #{name('total', number)}() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT count(*) FROM #{table}; END",
      "CREATE TRIGGER touch BEFORE UPDATE ON #{table} FOR EACH ROW EXECUTE FUNCTION #{name('touch', number)}()",
      "CREATE STATISTICS #{name('statistics', number)} ON owner_id, parent_id FROM #{table}",
      "ALTER TABLE #{table} REPLICA IDENTITY FULL",
      "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY",
      "CREATE POLICY owners ON #{table} USING (EXISTS (SELECT 1 FROM #{partitioned} WHERE id = owner_id))",
      "CREATE RULE forward AS ON DELETE TO #{view} DO INSTEAD DELETE FROM #{table} WHERE id = OLD.id",
      "COMMENT ON TABLE #{table} IS 'Table #{number}'",
      "COMMENT ON COLUMN #{table}.owner_id IS 'Owner #{number}'",
      "COMMENT ON INDEX index_#{table}_on_owner_id IS 'Index #{number}'",
      "COMMENT ON VIEW #{view} IS 'View #{number}'",
      "COMMENT ON FUNCTION #{name('function', number)}(integer) IS 'Function #{number}'"
    ]
  end

  def sqlite_statements(number)
    table = name('table', table_number(number))
    [
      view_statement(number),
      "CREATE TRIGGER #{name('touch', number)} AFTER UPDATE ON #{table} BEGIN UPDATE #{table} SET created_at = 0 WHERE id = NEW.id; END"
    ]
  end

  # Chains of five views, each selecting from the one before it
  def view_statement(number)
    source = (number % 5) == 1 ? name('table', table_number(number)) : name('view', number - 1)
    "CREATE VIEW #{name('view', number)} AS SELECT id, owner_id FROM #{source} WHERE owner_id > #{number}"
  end

  # One migration per table
  def migration_statements
    versions = (1..@tables).map { |number| "('#{20_240_101_000_000 + number}')" }
    ['CREATE TABLE schema_migrations (version varchar NOT NULL PRIMARY KEY)', "INSERT INTO schema_migrations VALUES #{versions.join(', ')}"]
  end

  # Spreads the other objects over the tables
  def table_number(number) = ((number - 1) % @tables) + 1

  def name(prefix, number) = format('%s_%05d', prefix, number)
end
