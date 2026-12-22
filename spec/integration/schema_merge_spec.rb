# frozen_string_literal: true

require 'rails_helper'
require 'better_structure_sql/schema_merge'

# Ground truth for the merge driver: merging the dumps of two branches must give the dump
# of a database that ran the migrations of both, or a conflict.
RSpec.describe BetterStructureSql::SchemaMerge do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Dir.mktmpdir }

  let(:base) do
    <<~SQL
      CREATE TABLE schema_migrations (version varchar NOT NULL PRIMARY KEY);
      INSERT INTO schema_migrations VALUES ('20260101000000'), ('20260102000000');
      CREATE TYPE mood AS ENUM ('sad', 'happy');
      CREATE TABLE accounts (id bigserial PRIMARY KEY, name text NOT NULL);
      CREATE TABLE users (id bigserial PRIMARY KEY, account_id bigint REFERENCES accounts, email text, CONSTRAINT users_email_check CHECK (email <> ''));
      CREATE TABLE gadgets (id bigserial PRIMARY KEY, kind text NOT NULL, note text);
      CREATE TABLE widgets (id bigserial PRIMARY KEY, label text);
      CREATE TABLE zebras (stripes integer);
      CREATE TABLE logs (id bigint, at date) PARTITION BY RANGE (at);
      CREATE INDEX index_users_on_account_id ON users (account_id);
      CREATE FUNCTION touch() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
      CREATE FUNCTION next_code() RETURNS integer LANGUAGE sql AS $$ SELECT 1 $$;
      CREATE VIEW account_names AS SELECT name FROM accounts;
    SQL
  end

  let(:changes) do
    {
      'a migration' => "INSERT INTO schema_migrations VALUES ('20260201000000')",
      'a later migration' => "INSERT INTO schema_migrations VALUES ('20260301000000')",
      'a table between others' => 'CREATE TABLE orders (id bigserial PRIMARY KEY, user_id bigint REFERENCES users); CREATE INDEX index_orders_on_user_id ON orders (user_id)',
      'a neighbouring table' => "CREATE TABLE payments (id bigserial PRIMARY KEY, amount numeric(10,2) DEFAULT 0); COMMENT ON TABLE payments IS 'Money; in'",
      'a table at the end' => 'CREATE TABLE zones (id integer PRIMARY KEY)',
      'a partitioned table' => 'CREATE TABLE visits (id bigint, at date) PARTITION BY RANGE (at); ' \
                               "CREATE TABLE visits_2026 PARTITION OF visits FOR VALUES FROM ('2026-01-01') TO ('2027-01-01')",
      'a column' => 'ALTER TABLE users ADD COLUMN nickname text',
      'a column with a constraint' => 'ALTER TABLE users ADD COLUMN age integer; ALTER TABLE users ADD CONSTRAINT users_age_check CHECK (age > 0)',
      'a reference' => 'ALTER TABLE users ADD COLUMN zebra_id bigint; ALTER TABLE accounts ADD COLUMN owner_id bigint REFERENCES users; CREATE INDEX index_accounts_on_owner_id ON accounts (owner_id)',
      'a dropped column' => 'ALTER TABLE widgets DROP COLUMN label',
      'a dropped table' => 'DROP TABLE widgets',
      'an enum' => "CREATE TYPE size AS ENUM ('s', 'm'); ALTER TABLE gadgets ADD COLUMN size size DEFAULT 's'",
      'a view' => 'CREATE VIEW user_emails AS SELECT email FROM users',
      'a trigger, the first of its section' => 'CREATE TRIGGER touch_users BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION touch()',
      'another trigger' => 'CREATE TRIGGER touch_accounts BEFORE UPDATE ON accounts FOR EACH ROW EXECUTE FUNCTION touch()',
      'an index' => 'CREATE INDEX index_users_on_email ON users (email)',
      'a dropped index' => 'DROP INDEX index_users_on_account_id',
      'a function' => 'CREATE FUNCTION add_one(x integer) RETURNS integer LANGUAGE sql IMMUTABLE AS $$ SELECT x + 1 $$',
      'a comment' => "COMMENT ON COLUMN users.email IS 'Login'",
      'a replaced view' => 'CREATE OR REPLACE VIEW account_names AS SELECT name, id FROM accounts',
      'a view that reads a later one' => 'CREATE VIEW a_names AS SELECT name FROM account_names',
      'a replaced function' => 'CREATE OR REPLACE FUNCTION touch() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN OLD; END $$',
      'a renamed column' => 'ALTER TABLE gadgets RENAME COLUMN kind TO sort',
      'another primary key' => 'ALTER TABLE gadgets DROP CONSTRAINT gadgets_pkey; ALTER TABLE gadgets ADD PRIMARY KEY (id, kind)',
      'a column of a changed table' => 'ALTER TABLE gadgets ADD COLUMN weight integer',
      'a renamed table' => 'ALTER TABLE zebras RENAME TO horses'
    }
  end

  # They have to do with each other, whether or not a database can run both
  let(:conflicts) do
    [['a dropped column', 'a dropped table'], ['a replaced view', 'a view that reads a later one'], ['a renamed column', 'another primary key']]
  end

  let(:dumps_of_both) { {} }

  # The schema of the suite comes back with the rollback of the example
  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute("DROP SCHEMA public CASCADE; CREATE SCHEMA public; #{base}")
  end

  after { FileUtils.rm_rf(temp_dir) }

  # Dump of a database with nothing but the base and the given changes
  def dump_of(*ddl)
    config = BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(temp_dir, 'structure.sql') }
    connection.transaction(requires_new: true) do
      ddl.each { |sql| connection.execute(sql) }
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
      raise ActiveRecord::Rollback
    end
    File.read(config.output_path)
  end

  # Whether a database that ran the changes in one order or the other has this dump
  def dump_of_both?(sql, pair)
    pair.permutation(2).any? { |names| sql == (dumps_of_both[names] ||= dump_of(*changes.values_at(*names))) }
  end

  it 'gives the dump of a database that has the changes of both branches, for any pair of changes' do
    original = dump_of
    dumps = changes.transform_values { |ddl| dump_of(ddl) }

    # Every eighth pair in the suite (each change at least once), all of them with BSS_MERGE_FULL=1
    pairs = changes.keys.combination(2).to_a
    pairs = pairs.each_slice(8).map(&:first) | conflicts unless ENV['BSS_MERGE_FULL']
    results = pairs.flat_map { |pair| [pair, pair.reverse] }.group_by do |ours, theirs|
      merge = described_class.new(original, dumps[ours], dumps[theirs])
      next :conflict if merge.conflicts.any?

      dump_of_both?(merge.to_s, [ours, theirs].sort) ? :same : :different
    end

    expect(results[:different]).to be_nil
    expect(results[:conflict]).to match_array(conflicts.flat_map { |pair| [pair, pair.reverse] })
  end

  # What the first branch did, and what cannot run after it
  {
    'an index on a dropped column' => ['ALTER TABLE users DROP COLUMN email', 'CREATE INDEX i ON users (email)'],
    'a foreign key to a dropped table' => ['DROP TABLE widgets', 'CREATE TABLE parts (widget_id bigint REFERENCES widgets)'],
    'a default that calls a renamed function' => ['ALTER FUNCTION next_code() RENAME TO new_code', 'ALTER TABLE zebras ADD COLUMN code integer DEFAULT next_code()'],
    'a second primary key' => ['ALTER TABLE zebras ADD PRIMARY KEY (stripes)', 'ALTER TABLE zebras ADD COLUMN id bigserial PRIMARY KEY'],
    'a partition that overlaps' => [
      "CREATE TABLE logs_a PARTITION OF logs FOR VALUES FROM ('2026-01-01') TO ('2027-01-01')",
      "CREATE TABLE logs_b PARTITION OF logs FOR VALUES FROM ('2026-06-01') TO ('2028-01-01')"
],
    'a function with other names for its arguments' => [
      'CREATE FUNCTION f(a integer) RETURNS integer LANGUAGE sql AS $$ SELECT 1 $$',
      'CREATE FUNCTION f(b integer) RETURNS integer LANGUAGE sql AS $$ SELECT 2 $$'
],
    'a new name for a renamed table' => ['ALTER TABLE zebras RENAME TO horses', 'ALTER TABLE zebras RENAME TO donkeys']
  }.each do |what, changes|
    it "marks a conflict where a database refuses #{what}" do
      expect { dump_of(*changes) }.to raise_error(ActiveRecord::StatementInvalid)

      original = dump_of
      changes.map { |ddl| dump_of(ddl) }.permutation(2) do |ours, theirs|
        expect(described_class.new(original, ours, theirs).conflicts).not_to be_empty
      end
    end
  end

  it 'marks a conflict when both branches change the same object in different ways' do
    merge = described_class.new(dump_of,
                                dump_of('ALTER TABLE users ALTER COLUMN email TYPE varchar(100)'),
                                dump_of('ALTER TABLE users ALTER COLUMN email SET NOT NULL', changes['a table at the end']))

    expect(merge.conflicts).to eq(['table users: the other side changed users.email'])
    expect(merge.to_s.scan(/^(?:<<<<<<<|=======|>>>>>>>).*$/)).to eq(['<<<<<<< ours', '=======', '>>>>>>> theirs'])
    expect(merge.to_s).to include('CREATE TABLE IF NOT EXISTS "zones"')
  end

  it 'marks a conflict when one branch drops a table the other one changes' do
    merge = described_class.new(dump_of, dump_of(changes['a dropped table']), dump_of(changes['a dropped column']))

    expect(merge.conflicts).to eq(['table widgets: the other side changed table widgets'])
  end
end
