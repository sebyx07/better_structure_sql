# frozen_string_literal: true

require_relative '../../../integration/lib/tasks/round_trip'

namespace :bss do
  desc 'Dump development, load the dump into the emptied test database, dump again and compare, in every layout'
  task round_trip: :environment do
    RoundTrip.check_app!(load: RoundTrip.method(:load_in_foreign_session)) { |connection| RoundTrip.show_create_all(connection) }
    RoundTrip.check_failed_load!
  end

  desc 'Same for the SQL fixtures in spec/fixtures/mysql_round_trip, with every bundled driver. FIXTURE=<path> runs one'
  task fixture_round_trip: :environment do
    fixtures = ENV['FIXTURE'] ? [Pathname(ENV['FIXTURE']).expand_path(Rake.original_dir)] : RoundTrip::FIXTURES.glob('*.sql').sort
    drivers = ENV['DB_ADAPTER'] ? [ENV['DB_ADAPTER']] : %w[mysql2 trilogy]
    abort "No fixtures in #{RoundTrip::FIXTURES}" if fixtures.empty?

    fixtures.product(drivers) { |fixture, driver| RoundTrip.check_fixture!(fixture, driver) }
  end
end

# What the MySQL and MariaDB tasks add to the shared helpers
module RoundTrip
  FIXTURES = Rails.root.join('../spec/fixtures/mysql_round_trip')

  # An application's connection at its most unhelpful: a time zone no server or CI runner is in, and a
  # character set that cannot hold the dump
  LOAD_SESSION = { encoding: 'latin1', collation: nil, variables: { time_zone: '+05:00' } }.freeze
  SESSION_SETTINGS = %w[sql_mode time_zone character_set_client character_set_results character_set_connection collation_connection].freeze

  module_function

  # Loads the fixture into a database of its own, then checks that database
  def check_fixture!(fixture, driver)
    source, target = %w[source target].map { |role| fixture_database(role, driver) }
    ActiveRecord::Tasks::DatabaseTasks.purge(source)
    connection = ActiveRecord::Base.establish_connection(source).lease_connection
    sql = fixture.read
    return puts "Skipped: #{fixture.basename}, #{sql.lines.first.delete_prefix('-- ')}" unless supported?(connection, sql)

    BetterStructureSql::SqlLexer.new(sql, dialect: :mysql).statements.each { |statement| connection.execute(statement.text) }
    ActiveRecord::Tasks::DatabaseTasks.purge(target)
    check!(source, target, "#{fixture.basename('.sql')}_#{driver}", load: method(:load_in_foreign_session)) do |connection|
      show_create_all(connection)
    end
  end

  # What a dump means must not depend on the session that loads it: TIMESTAMP defaults are read in the
  # session's time zone, text in its character set, and both go wrong without an error
  def load_in_foreign_session(target, path)
    before = session_of(connect_foreign(target))
    BetterStructureSql::SchemaLoader.new.load(path)
    check_session!(before, path)
  end

  # A load that stops between the SET of an object and the one that restores it
  def check_failed_load!
    file = Rails.root.join('tmp/round_trip/failed_load.sql')
    file.write(<<~SQL)
      SET @saved_time_zone = @@time_zone, @saved_sql_mode = @@sql_mode, time_zone = '+09:00', sql_mode = 'ANSI_QUOTES';
      CREATE EVENT broken ON SCHEDULE EVERY 1 NOPE DO SELECT 1;
      SET time_zone = @saved_time_zone, sql_mode = @saved_sql_mode;
    SQL
    before = session_of(connect_foreign(ActiveRecord::Base.configurations.find_db_config('test')))
    BetterStructureSql::SchemaLoader.new.load(file)
    abort "#{file} loaded, but its second statement is not valid SQL"
  rescue BetterStructureSql::SchemaLoader::LoadError
    check_session!(before, file)
    puts 'Failed load OK: the session is as it was'
  end

  def connect_foreign(target)
    configuration = target.configuration_hash.merge(LOAD_SESSION)
    ActiveRecord::Base.establish_connection(ActiveRecord::DatabaseConfigurations::HashConfig.new(target.env_name, target.name, configuration))
    ActiveRecord::Base.lease_connection
  end

  def session_of(connection)
    SESSION_SETTINGS.index_with { |name| connection.select_value("SELECT @@#{name}") }
  end

  def check_session!(before, path)
    changed = before.to_a - session_of(ActiveRecord::Base.lease_connection).to_a
    abort "Loading #{path} did not restore the session. Before: #{changed.to_h}" if changed.any?
  end

  def fixture_database(role, driver)
    development = ActiveRecord::Base.configurations.find_db_config('development')
    configuration = development.configuration_hash.merge(adapter: driver, database: "#{development.database}_fixture_#{role}")
    ActiveRecord::DatabaseConfigurations::HashConfig.new('development', "fixture_#{role}", configuration)
  end

  # A fixture for some servers only says so in its first line:
  # "-- requires mysql", "-- requires mariadb" or "-- requires mysql >= 8.4"
  def supported?(connection, sql)
    return true unless sql.start_with?('-- requires')

    server, version = sql.match(/\A-- requires (mysql|mariadb)(?: >= (\d+(?:\.\d+)*))?$/)&.captures
    abort "Unknown requirement: #{sql.lines.first}" unless server

    server == (connection.mariadb? ? 'mariadb' : 'mysql') && (version.nil? || connection.database_version >= version)
  end

  # Every object as the server itself reports it, without what legitimately differs between
  # databases: AUTO_INCREMENT counters, the DEFINER and the order of a table's keys
  def show_create_all(connection)
    objects(connection).map { |kind, name| show_create(connection, kind, name) }.join(";\n\n")
  end

  def objects(connection)
    connection.select_rows(<<~SQL.squish)
      SELECT IF(TABLE_TYPE = 'VIEW', 'VIEW', IF(TABLE_TYPE = 'SEQUENCE', 'SEQUENCE', 'TABLE')), TABLE_NAME
        FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE()
      UNION ALL SELECT ROUTINE_TYPE, ROUTINE_NAME FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()
      UNION ALL SELECT 'TRIGGER', TRIGGER_NAME FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()
      UNION ALL SELECT 'EVENT', EVENT_NAME FROM information_schema.EVENTS WHERE EVENT_SCHEMA = DATABASE()
      ORDER BY 1, 2
    SQL
  end

  def show_create(connection, kind, name)
    row = connection.select_one("SHOW CREATE #{kind} #{connection.quote_table_name(name)}")
    # "Create View", "Create Procedure", ...; a sequence comes as "Create Table"
    sql = normalize(row.find { |column, _| column.start_with?('Create ') || column == 'SQL Original Statement' }.last)
    sql = sort_table_keys(sql) if kind == 'TABLE'
    sql = without_database_name(sql, connection.current_database)
    sql = without_implied_start(connection, name, sql) if kind == 'EVENT'
    [*session_settings(row), sql].join("\n")
  end

  # The session settings stored with a routine, trigger or event decide what its body means
  def session_settings(row)
    settings = row.slice('sql_mode', 'time_zone', 'collation_connection')
    settings['sql_mode'] &&= settings['sql_mode'].split(',').sort.join(',')
    settings.map { |name, value| "-- #{name}: #{value}" }
  end

  # MariaDB reports "TRIGGER app.name ... ON app /* comment */ . table" as it was typed and qualifies the
  # sequences of defaults and views; a dump cannot name the database it is loaded into. A fixture has a table
  # named like its source database, whose columns lose their qualifier here on both sides.
  def without_database_name(sql, database)
    names = [database, database.sub(/_target\z/, '_source')].uniq.map { |name| Regexp.escape(name) }
    space = %r{(?>\s|/\*.*?\*/|(?:--\s|\#)[^\n]*)*}m
    sql.gsub(/(["`]?)\b(?:#{names.join('|')})\1#{space}\.#{space}/, '')
  end

  # An event created without STARTS reports its creation time there
  def without_implied_start(connection, name, sql)
    created = connection.select_value(<<~SQL.squish)
      SELECT CONVERT_TZ(CREATED, @@time_zone, TIME_ZONE) FROM information_schema.EVENTS
      WHERE EVENT_SCHEMA = DATABASE() AND EVENT_NAME = #{connection.quote(name)}
    SQL
    sql.sub(" STARTS '#{created.strftime('%F %T')}'", '')
  end

  # Index and constraint lines are listed in creation order, which a load
  # legitimately changes; column order is significant and kept.
  def sort_table_keys(sql)
    header, *body, footer = sql.lines.map(&:chomp)
    columns, keys = body.map { |line| line.delete_suffix(',') }.partition { |line| line.start_with?('  `') }
    [header, (columns + keys.sort).join(",\n"), footer].join("\n")
  end

  # MySQL 8 prints "CHARACTER SET x" before COLLATE only for columns whose
  # charset was spelled out (e.g. added by ALTER TABLE); the column is the same.
  def normalize(sql)
    # MariaDB 10 prints a binary default as raw bytes
    sql.scrub { |bytes| bytes.unpack1('H*') }
       .sub(/ AUTO_INCREMENT=\d+/, '')
       .sub(/ DEFINER=(["`])(?:(?!\1).|\1\1)*\1@(["`])(?:(?!\2).|\2\2)*\2/, '')
       .gsub(/ CHARACTER SET (\w+) (?=COLLATE \1_)/, ' ')
  end
end
