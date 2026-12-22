# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::ForeignKeys do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }
  let(:definition) { 'FOREIGN KEY (guest_id) REFERENCES guests(id)' }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute(<<~SQL)
      CREATE TABLE guests (id int PRIMARY KEY);
      CREATE TABLE stays (id int, guest_id int) PARTITION BY RANGE (id);
      CREATE TABLE stays_low PARTITION OF stays FOR VALUES FROM (0) TO (100) PARTITION BY RANGE (id);
      CREATE TABLE stays_lowest PARTITION OF stays_low FOR VALUES FROM (0) TO (10);
      CREATE TABLE stays_high PARTITION OF stays FOR VALUES FROM (100) TO (200);
    SQL
  end

  it 'returns the key of a partitioned table once' do
    connection.execute("ALTER TABLE stays ADD CONSTRAINT stays_guest #{definition}")

    expect(adapter.fetch_foreign_keys(connection)).to eq([
      { table: 'stays', schema: 'public', name: 'stays_guest', definition:, level: 0 }
    ])
  end

  it "returns a partition's key with another name first, one level below the key that adopts it" do
    connection.execute(<<~SQL)
      ALTER TABLE stays_lowest ADD CONSTRAINT lowest_guest #{definition};
      ALTER TABLE stays_low ADD CONSTRAINT low_guest #{definition};
      ALTER TABLE stays ADD CONSTRAINT stays_guest #{definition};
      ALTER TABLE stays_high ADD CONSTRAINT high_only #{definition} ON DELETE CASCADE;
    SQL

    expect(adapter.fetch_foreign_keys(connection)).to eq([
      { table: 'stays_lowest', schema: 'public', name: 'lowest_guest', definition:, level: 0 },
      { table: 'stays_low', schema: 'public', name: 'low_guest', definition:, level: 1 },
      { table: 'stays', schema: 'public', name: 'stays_guest', definition:, level: 2 },
      { table: 'stays_high', schema: 'public', name: 'high_only', definition: "#{definition} ON DELETE CASCADE", level: 0 }
    ])
  end

  # PostgreSQL copies the column numbers of SET NULL (column) to the keys of partitions without translating them, so for a
  # partition that numbers its columns differently it prints a column that may not even belong to the key. The number of
  # hotel in nights_own is that of room in nights: still its own, because it had the key before.
  it 'does not trust the SET columns PostgreSQL prints for a copied key, only those of an adopted one' do
    skip 'requires PostgreSQL 15' if connection.select_value('SHOW server_version_num').to_i < 150_000
    connection.execute(<<~SQL)
      CREATE TABLE rooms (hotel int, number int, PRIMARY KEY (hotel, number));
      CREATE TABLE nights (day int, hotel int, room int) PARTITION BY LIST (day);
      CREATE TABLE nights_copied (gone int, day int, hotel int, room int);
      CREATE TABLE nights_renamed (gone int, day int, hotel int, room int);
      CREATE TABLE nights_own (gone int, day int, hotel int, room int,
        CONSTRAINT own_room FOREIGN KEY (hotel, room) REFERENCES rooms ON DELETE SET NULL (hotel));
      ALTER TABLE nights_copied DROP COLUMN gone;
      ALTER TABLE nights_renamed DROP COLUMN gone;
      ALTER TABLE nights_own DROP COLUMN gone;
      ALTER TABLE nights ATTACH PARTITION nights_copied FOR VALUES IN (1);
      ALTER TABLE nights ATTACH PARTITION nights_renamed FOR VALUES IN (2);
      ALTER TABLE nights ADD CONSTRAINT nights_room FOREIGN KEY (hotel, room) REFERENCES rooms ON DELETE SET NULL (room);
      ALTER TABLE nights_renamed RENAME CONSTRAINT nights_room TO renamed_room;
      ALTER TABLE nights ATTACH PARTITION nights_own FOR VALUES IN (3);
    SQL
    room = 'FOREIGN KEY (hotel, room) REFERENCES rooms(hotel, number) ON DELETE SET NULL'

    expect(adapter.fetch_foreign_keys(connection).map { |key| key.values_at(:name, :definition) }).to eq([
      ['own_room', "#{room} (hotel)"], ['renamed_room', "#{room} (room)"], ['nights_room', "#{room} (room)"]
    ])
  end

  # connoinherit says whether the partition's key was adopted (true) or created by the parent's key (false).
  # The dump always restores a renamed key by adoption, so the value can change; what the keys do cannot.
  it 'restores a renamed partition key that behaves the same, though connoinherit differs' do
    connection.execute(<<~SQL)
      ALTER TABLE stays ADD CONSTRAINT stays_guest #{definition};
      ALTER TABLE stays_high RENAME CONSTRAINT stays_guest TO high_guest;
    SQL
    before = [not_inherited('high_guest'), keys_after_changes]

    statements = adapter.fetch_foreign_keys(connection).map { |key| BetterStructureSql::Generators::ForeignKeyGenerator.new(nil, adapter).generate(key) }
    connection.execute("ALTER TABLE stays DROP CONSTRAINT stays_guest; #{statements.join}")

    expect(before.first).to be(false)
    expect(not_inherited('high_guest')).to be(true)
    expect(keys_after_changes).to eq(before.last)
    expect(before.last.map { |row| row.first(2) }).to include(%w[stays_created stays_guest], %w[stays_attached stays_guest], %w[stays_high high_guest])
    expect(before.last.map(&:first)).not_to include('stays_heir')
  end

  def not_inherited(name)
    connection.select_value("SELECT connoinherit FROM pg_constraint WHERE conname = #{connection.quote(name)}")
  end

  # Foreign keys once partitions were created, attached and detached, and a table inherits from the detached one
  def keys_after_changes
    keys = nil
    connection.transaction(requires_new: true) do
      connection.execute(<<~SQL)
        CREATE TABLE stays_created PARTITION OF stays FOR VALUES FROM (200) TO (300);
        CREATE TABLE stays_attached (id int, guest_id int);
        ALTER TABLE stays ATTACH PARTITION stays_attached FOR VALUES FROM (300) TO (400);
        ALTER TABLE stays DETACH PARTITION stays_high;
        CREATE TABLE stays_heir () INHERITS (stays_high);
      SQL
      keys = connection.select_rows(<<~SQL)
        SELECT conrelid::regclass::text, conname, conislocal, coninhcount, convalidated, pg_get_constraintdef(oid)
        FROM pg_constraint WHERE contype = 'f' ORDER BY 1, 2
      SQL
      raise ActiveRecord::Rollback
    end
    keys
  end
end
