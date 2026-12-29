# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::SchemaHistory do
  # Stored oldest first, one day apart
  def store(*contents, format_type: 'sql')
    @day ||= Time.utc(2026, 1, 1)
    contents.map do |content|
      version = BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type:, pg_version: '17.0')
      version.update!(created_at: @day += 1.day)
      version
    end
  end

  # The versions are read in the dialect of the database, whatever the suite runs on
  def dialect(dialect)
    adapter = instance_double(BetterStructureSql::Adapters::BaseAdapter, dialect:)
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).and_return(adapter)
  end

  def summary(history)
    history.entries.map { |entry| [entry.version_id, entry.change.action, entry.change.object_type, entry.change.name] }
  end

  let(:users)         { 'CREATE TABLE "users" (id bigint);' }
  let(:changed_users) { 'CREATE TABLE "users" (id bigint, name text);' }
  let(:posts)         { 'CREATE TABLE "posts" (id bigint);' }

  it 'lists the versions an object was added, changed and removed in, newest first' do
    versions = store(posts, "#{posts}\n#{users}", "#{posts}\n#{changed_users}", "-- moved\n#{changed_users}\n#{posts}", posts)
    history = described_class.new('users')

    expect(summary(history)).to eq(
      [
        [versions[4].id, :removed, 'table', 'users'],
        [versions[2].id, :changed, 'table', 'users'],
        [versions[1].id, :added, 'table', 'users']
      ]
    )
    expect(history.entries.map(&:created_at)).to eq(versions.values_at(4, 2, 1).map(&:created_at))
    expect(history.entries.map(&:previous_version_id)).to eq(versions.values_at(3, 1, 0).map(&:id))
    expect(history.entries[1].change).to have_attributes(old_sql: users, new_sql: changed_users)
    expect(history).not_to be_in_oldest_version
  end

  it 'leaves out a damaged version, which would look as if it had removed what was cut off' do
    versions = store("#{posts}\n#{users}", "#{posts}\n#{users}\n-- more", "#{posts}\n#{users}")
    versions[1].update_columns(content: posts)
    history = described_class.new('users')

    expect(history.entries).to eq([])
    expect(history.damaged_version_ids).to eq([versions[1].id])
  end

  it 'does not claim that the oldest stored version added what it holds' do
    store(users, "#{users}\n#{posts}")
    history = described_class.new('users')

    expect(history.entries).to eq([])
    expect(history).to be_in_oldest_version
  end

  it 'has nothing to say about an object no version holds, or without versions' do
    expect(described_class.new('users').entries).to eq([])
    expect(described_class.new('users')).not_to be_in_oldest_version

    store(posts, users)
    expect(described_class.new('user').entries).to eq([])
  end

  it 'looks at the given object type, or at any with nil' do
    comment = 'COMMENT ON TABLE "users" IS \'people\';'
    first, second = store(posts, "#{users}\nCREATE VIEW users_view AS SELECT 1;\nCREATE INDEX users ON posts (id);\n#{comment}")

    expect(first.id).to be < second.id
    expect(summary(described_class.new('users_view', object_type: 'view'))).to eq([[second.id, :added, 'view', 'users_view']])
    expect(summary(described_class.new('users_view'))).to eq([])
    expect(summary(described_class.new('users', object_type: nil))).to eq([[second.id, :added, 'index', 'users on posts'], [second.id, :added, 'table', 'users']])
    expect(summary(described_class.new('table users', object_type: 'comment'))).to eq([[second.id, :added, 'comment', 'table users']])
  end

  it 'finds an object whose name needs quotes by the name alone' do
    second = store(posts, 'CREATE TABLE "order-items" (id bigint);').last

    expect(summary(described_class.new('order-items'))).to eq([[second.id, :added, 'table', '"order-items"']])
  end

  it 'finds a MySQL object whose name needs quotes, too' do
    key = BetterStructureSql::SchemaDiff::ObjectKey.of('CREATE TABLE `order-items` (`id` bigint);', :mysql)

    expect(%w[order-items order].map { |name| key.named?(name) }).to eq([true, false])
  end

  it 'starts again after an error half way, instead of reporting what it had' do
    second = store(posts, users).last
    history = described_class.new('users')
    calls = 0
    allow(BetterStructureSql::SchemaDiff).to receive(:statements).and_wrap_original do |original, *arguments|
      raise ActiveRecord::ConnectionFailed, 'no answer' if (calls += 1) == 2

      original.call(*arguments)
    end

    expect { history.entries }.to raise_error(ActiveRecord::ConnectionFailed)
    expect(summary(history)).to eq([[second.id, :added, 'table', 'users']])
  end

  it 'reads the content of the versions where they are' do
    elsewhere = Class.new(BetterStructureSql::SchemaVersion) { def self.name = 'VersionElsewhere' }
    elsewhere.establish_connection(adapter: 'sqlite3', database: ':memory:')
    BetterStructureSql.connection(elsewhere).create_table(elsewhere.table_name) do |t|
      t.string(:format_type)
      t.text(:content)
      t.string(:content_hash)
      t.timestamps
    end
    elsewhere.insert_all!([posts, users].map { |content| { format_type: 'sql', content:, content_hash: Digest::MD5.hexdigest(content) } })

    expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    expect(summary(described_class.new('users', versions: elsewhere.all))).to eq([[2, :added, 'table', 'users']])
  ensure
    elsewhere&.remove_connection
  end

  it 'finds a MySQL routine together with its session settings' do
    adapter = instance_double(BetterStructureSql::Adapters::BaseAdapter, dialect: :mysql)
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).and_return(adapter)
    routine = ->(mode) { "SET @saved_sql_mode = @@sql_mode, sql_mode = '#{mode}';\nCREATE PROCEDURE `p`() SELECT 1;\nSET sql_mode = @saved_sql_mode;" }
    versions = store(routine['ANSI'], routine['TRADITIONAL'])

    expect(summary(described_class.new('p', object_type: 'procedure'))).to eq([[versions[1].id, :changed, 'procedure', 'p']])
  end

  it 'only parses the versions it is given' do
    versions = store(posts, users, changed_users)
    history = described_class.new('users', versions: BetterStructureSql::SchemaVersion.where(id: versions.last(2).map(&:id)))

    expect(summary(history)).to eq([[versions[2].id, :changed, 'table', 'users']])
    expect(history).to be_in_oldest_version
  end

  it 'follows the sequence of a serial column from the statements of dumps before 1.0 into the column' do
    dialect(:postgresql)
    spelled_out = <<~SQL
      CREATE SEQUENCE IF NOT EXISTS "users_id_seq"
        START WITH 1
        MINVALUE 1
        MAXVALUE 9223372036854775807;
      CREATE TABLE IF NOT EXISTS "users" (
        "id" bigint NOT NULL DEFAULT nextval('users_id_seq'::regclass)
      );
      ALTER SEQUENCE "users_id_seq" OWNED BY "users"."id";
    SQL
    serial = %(CREATE TABLE IF NOT EXISTS "users" (\n  "id" bigserial\n);)
    store(spelled_out, serial, "#{serial}\nCREATE INDEX i ON users (id);", serial.sub('bigserial', 'bigint NOT NULL'))

    history = described_class.new('users_id_seq', object_type: nil)
    expect(history.entries.map { |entry| [entry.change.action, entry.change.object_type] }).to eq([[:removed, 'sequence'], [:removed, 'sequence owner']])
    expect(history).to be_in_oldest_version
    expect(described_class.new('users').entries.map { |entry| entry.change.destructive? }).to eq([true])
  end

  # What SchemaDiff takes for the same schema. The page of the web UI links every entry to that comparison
  describe 'with dumps of before and after 1.0 of the same database' do
    def changes_of(*names) = names.index_with { |name| summary(described_class.new(name, object_type: nil)).map { |_id, *change| change } }.reject { |_, changes| changes.empty? }

    it 'has no entry for a serial column, its sequence and the order of the versions' do
      dialect(:postgresql)
      inserts = ->(*versions) { versions.map { |list| "INSERT INTO \"schema_migrations\" (version) VALUES\n#{list.map { |version| "('#{version}')" }.join(",\n")}\nON CONFLICT DO NOTHING;" }.join("\n") }
      old_dump = <<~SQL
        CREATE SEQUENCE IF NOT EXISTS "t_id_seq"
          START WITH 1
          MINVALUE 1
          MAXVALUE 9223372036854775807;
        CREATE TABLE IF NOT EXISTS "t" (
          "id" bigint NOT NULL DEFAULT nextval('t_id_seq'::regclass)
        );
        ALTER SEQUENCE "t_id_seq" OWNED BY "t"."id";
        #{inserts[%w[1 2], %w[3]]}
      SQL
      store(old_dump, %(CREATE TABLE IF NOT EXISTS "t" (\n  "id" bigserial\n);\n#{inserts[%w[3 1 2]]}))

      expect(changes_of('t', 't_id_seq', 'schema_migrations')).to eq({})
      expect(%w[t t_id_seq schema_migrations].map { |name| described_class.new(name, object_type: nil) }).to all(be_in_oldest_version)
    end

    it 'has no entry for MySQL keys, the settings they need, and query log tags' do
      dialect(:mysql)
      columns = "  `id` bigint NOT NULL,\n  `a_id` bigint"
      store("CREATE TABLE IF NOT EXISTS `t` (\n#{columns}\n);\nCREATE INDEX `i` ON `t` (`a_id`);\nALTER TABLE `t` ADD CONSTRAINT `fk` FOREIGN KEY (`a_id`) REFERENCES `a` (`id`);",
            "SET foreign_key_checks = 0;\nCREATE TABLE IF NOT EXISTS `t` (\n#{columns},\n  KEY `i` (`a_id`),\n  CONSTRAINT `fk` FOREIGN KEY (`a_id`) REFERENCES `a` (`id`)\n);")

      expect(changes_of('t', 'i', 'fk', 'foreign_key_checks')).to eq({})

      dialect(:sqlite)
      store(%(CREATE INDEX "tagged" ON "t" ("id") /*application='Blog'*/;), 'CREATE INDEX "tagged" ON "t" ("id");')
      expect(described_class.new('tagged', object_type: 'index', versions: BetterStructureSql::SchemaVersion.last(2).then { |last| BetterStructureSql::SchemaVersion.where(id: last) }).entries).to eq([])
    end

    it 'has no entry for the line breaks of a checkout on Windows' do
      dump = "#{users}\n\n#{posts}\n".gsub('(', "(\n  ")
      store(dump, dump.gsub("\n", "\r\n"))

      expect(changes_of('users', 'posts')).to eq({})
    end
  end

  it 'finds the versions of migrations, one by one or as the list' do
    list = ->(*versions) { "INSERT INTO \"schema_migrations\" (version) VALUES #{versions.map { |version| "('#{version}')" }.join(', ')};" }
    first, second = store(list['1', '20260101'], list['1', '20260101', '20260202'])

    expect(first.id).to be < second.id
    expect(summary(described_class.new('20260202', object_type: 'migration'))).to eq([[second.id, :added, 'migration', '20260202']])
    expect(summary(described_class.new('schema_migrations', object_type: nil))).to eq([[second.id, :added, 'migration', '20260202']])
    expect(described_class.new('20260101', object_type: 'migration')).to be_in_oldest_version
    expect(described_class.new('20260202', object_type: 'migration')).not_to be_in_oldest_version
  end

  it 'skips Ruby schemas' do
    first = store(posts).first
    store('ActiveRecord::Schema.define { create_table "users" }', format_type: 'rb')
    last = store(users).first

    expect(first.id).to be < last.id
    expect(summary(described_class.new('users'))).to eq([[last.id, :added, 'table', 'users']])
  end
end
