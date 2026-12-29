# frozen_string_literal: true

require 'rails_helper'
require 'better_structure_sql/schema_merge'
require 'support/postgresql_catalog'
require 'support/random_migrations'

# Random migrations on two branches of a random schema, on a real server. The merged dump must be the one of a database
# that ran both, or a conflict. And the comparison of two dumps must see what the catalog says has changed.
#
#   BSS_MERGE_SEED=42   check this seed only, e.g. the one a failure printed
#   BSS_MERGE_RUNS=500  check that many consecutive seeds, from a random one on
RSpec.describe BetterStructureSql::SchemaMerge do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Dir.mktmpdir }
  # What stays of a branch: its changes and the schema they led to
  let(:branch)     { Data.define(:changes, :dump, :catalog) }
  let(:seeds) do
    next [Integer(ENV['BSS_MERGE_SEED'])] if ENV['BSS_MERGE_SEED']
    # Half of them merge, the others are wrong as soon as a rule of the driver is missing
    next [4, 5, 12, 19, 26, 33] unless ENV['BSS_MERGE_RUNS']

    Random.rand(1_000_000).then { |first| first...(first + Integer(ENV.fetch('BSS_MERGE_RUNS'))) }
  end

  # The schema of the suite comes back with the rollback of the example
  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  after { FileUtils.rm_rf(temp_dir) }

  def undone
    result = nil
    connection.transaction(requires_new: true) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  def empty_schema
    connection.execute('DROP SCHEMA public CASCADE; CREATE SCHEMA public')
  end

  def dump
    config = BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(temp_dir, 'structure.sql') }
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    File.read(config.output_path)
  end

  def migrated(count, version, random, **names)
    changes = RandomMigrations.new(connection, random, **names).run(count) << "INSERT INTO schema_migrations VALUES ('#{version}')"
    connection.execute(changes.last)
    branch.new(changes:, dump:, catalog: PostgresqlCatalog.fingerprint(connection))
  end

  # The dump of a database that ran both branches, in each order it accepts. A change both have is one change, or
  # done twice: a dump does not tell
  def possible_dumps(ours, theirs)
    [ours.changes + theirs.changes, theirs.changes + ours.changes].flat_map { |changes| [changes.uniq, changes] }.uniq.filter_map do |changes|
      undone do
        changes.each { |sql| connection.execute(sql) }
        dump
      end
    rescue ActiveRecord::StatementInvalid
      nil
    end
  end

  # In a real database the columns of one branch stand behind those of the other, in every table: the merge cannot know
  # in which order the branches ran
  def without_order(sql)
    entries = described_class::Dump.new(sql, dialect: :postgresql, path: 'structure.sql').entries
    entries.map do |entry|
      table = described_class::Table.parse(entry.text, :postgresql) if entry.object.object_type == 'table'
      table ? [table.head, *table.elements.map(&:text).sort, table.tail].join("\n") : entry.text
    end.sort
  end

  # @return [String] The dump of a database that loaded the merged one
  def reloaded(sql)
    undone do
      empty_schema
      BetterStructureSql::SqlLexer.new(sql).statements.each { |statement| connection.execute(statement.text) }
      dump
    end
  end

  # Both branches dropped one object, under whatever name: no database runs the second DROP
  def dropped_by_both?(ours, theirs)
    [ours, theirs].map { |branch| dropped_names(branch.changes) }.reduce(:&).any?
  end

  # The names that what a branch dropped had before the branch
  def dropped_names(changes)
    first_names = Hash.new { |_, name| name }
    changes.flat_map do |sql|
      names = sql.scan(/"[^"]+"|\w+/).map { |name| name.delete('"') }
      if sql.match?(/\bRENAME (?:(?:COLUMN|CONSTRAINT) \S+ )?TO\b/)
        # ALTER TABLE a RENAME COLUMN b TO c, ALTER TRIGGER a ON b RENAME TO c
        first_names[names.last] = first_names[names[sql.include?(' RENAME TO ') ? 2 : -3]]
      end
      sql.match?(/\bDROP\b/) ? (names - %w[DROP TABLE ALTER INDEX COLUMN CASCADE]).map { |name| first_names[name] } : []
    end
  end

  def wrong_merge(base, ours, theirs)
    merge = described_class.new(base.dump, ours.dump, theirs.dump)
    return if merge.conflicts.any?

    possible = possible_dumps(ours, theirs)
    return if possible.include?(merge.to_s)
    return ('no database runs both branches' unless dropped_by_both?(ours, theirs)) if possible.empty?

    again = reloaded(merge.to_s)
    "merged and migrated differ:\n#{BetterStructureSql::SchemaDiff.new(merge.to_s, possible.first)}" if possible.none? { |sql| without_order(sql) == without_order(again) }
  rescue ActiveRecord::StatementInvalid => e
    "the merged dump does not load: #{e.message}"
  end

  def unseen_change(base, branch)
    seen = BetterStructureSql::SchemaDiff.new(base.dump, branch.dump).changes.reject { |change| change.object_type == 'migration' }
    changed = base.catalog != branch.catalog
    "the catalog #{changed ? 'changed' : 'did not change'}, the comparison found #{seen.map(&:to_s)}" if changed != seen.any?
  end

  it 'gives the dump of a database that ran both branches, or a conflict, and no change of a branch goes unseen' do
    merged = 0
    failures = seeds.filter_map do |seed|
      random = Random.new(seed)
      undone do
        empty_schema
        connection.execute('CREATE TABLE schema_migrations (version varchar NOT NULL PRIMARY KEY)')
        base = migrated(6 + random.rand(14), 1, random, suffix: 'z', shared: 60)
        ours = undone { migrated(1 + random.rand(4), 2, random, suffix: 'a', shared: 30) }
        theirs = undone { migrated(1 + random.rand(4), 3, random, suffix: 'b', shared: 30) }

        merged += 1 if described_class.new(base.dump, ours.dump, theirs.dump).conflicts.empty?
        problem = wrong_merge(base, ours, theirs) || unseen_change(base, ours) || unseen_change(base, theirs)
        next unless problem

        "Seed #{seed}: #{problem}\nRerun with BSS_MERGE_SEED=#{seed}\n\n" + { base:, ours:, theirs: }.map { |name, branch| "#{name}:\n#{branch.changes.map { |sql| "  #{sql}\n" }.join}" }.join
      end
    end

    expect(failures.join("\n")).to eq('')
    # Or it would prove nothing
    expect(merged).to be > seeds.size / 3 if seeds.size > 20
  end
end
