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

    statements = BetterStructureSql::SqlLexer.new(sql, dialect: :mysql).statements.map(&:text)
    statements.each { |statement| connection.execute(statement) }
    ActiveRecord::Tasks::DatabaseTasks.purge(target)
    check!(source, target, "#{fixture.basename('.sql')}_#{driver}", load: method(:load_in_foreign_session)) do |connection|
      show_create_all(connection)
    end
    check_query_log_tags!(source, statements, "#{fixture.basename('.sql')}_#{driver}")
  end

  # The servers store the comment Rails appends to every statement in development with some of the objects. A dump
  # of a database that was migrated there is the one of a database that was not, however a migration ends its SQL.
  def check_query_log_tags!(source, statements, name)
    directory = Rails.root.join('tmp/round_trip/query_log_tags', name)
    single_file_dump(source, directory.join('source/dump.sql'))
    [';', '', "\n"].each do |ending|
      ActiveRecord::Tasks::DatabaseTasks.purge(source)
      connection = ActiveRecord::Base.establish_connection(source).lease_connection
      with_query_log_tags { statements.each { |statement| connection.execute(statement.delete_suffix(';') + ending) } }
      single_file_dump(source, directory.join('target/dump.sql'))
      fail_with_diff(name, "query log tags after #{ending.inspect}", directory) unless identical?(directory)
    end
    puts "Query log tags OK: #{name}"
  end

  def with_query_log_tags
    logs = ActiveRecord::QueryLogs
    before = logs.tags
    logs.tags = [{ application: 'Blog' }]
    ActiveRecord.query_transformers << logs
    yield
  ensure
    ActiveRecord.query_transformers.delete(logs)
    logs.tags = before
  end

  def single_file_dump(db_config, path)
    connection = ActiveRecord::Base.establish_connection(db_config).lease_connection
    config = BetterStructureSql.configuration.dup
    config.output_path = path
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
  end

  # What a dump means must not depend on the session that loads it: TIMESTAMP defaults are read in the
  # session's time zone, text in its character set, and both go wrong without an error
  def load_in_foreign_session(target, path)
    before = session_of(connect_foreign(target))
    BetterStructureSql::SchemaLoader.new.load(path)
    check_session!(before, path)
    # MariaDB 11.8 reads the times in an expression in the time zone of the session that opens the table first
    ActiveRecord::Base.lease_connection.execute('FLUSH TABLES')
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
    sql = "#{sort_table_keys(sql)}\n-- rows by: #{row_order(connection, name)}" if kind == 'TABLE'
    sql = without_added_conditions(sql) if kind == 'VIEW'
    sql = with_catalog_text(connection, kind, name, sql) if %w[FUNCTION PROCEDURE EVENT].include?(kind)
    sql = without_database_name(sql, connection.current_database)
    sql = without_implied_start(connection, name, sql) if kind == 'EVENT'
    sql = "#{sql}\n-- fires as number: #{firing_order(connection, name)}" if kind == 'TRIGGER'
    [*session_settings(row), sql].join("\n")
  end

  # The servers print the name and the comment of what a latin1 connection created in the wrong character set,
  # and always escape the comment, so that the text does not tell whether they are right. The catalog does.
  def with_catalog_text(connection, kind, name, sql)
    column, table, key = kind == 'EVENT' ? %w[EVENT_COMMENT EVENTS EVENT] : %w[ROUTINE_COMMENT ROUTINES ROUTINE]
    comment = connection.select_value(<<~SQL.squish)
      SELECT #{column} FROM information_schema.#{table} WHERE #{key}_SCHEMA = DATABASE() AND #{key}_NAME = #{connection.quote(name)}
      #{"AND ROUTINE_TYPE = '#{kind}'" unless kind == 'EVENT'}
    SQL
    sql = sql.sub(/(?<=#{kind} )(["`])(?:(?!\1).|\1\1)*\1/, name)
    sql = sql.sub(/COMMENT '(?:[^'\\]|\\.|'')*'(?= DO |$)/m, 'COMMENT') unless comment.empty?
    "-- comment: #{comment.inspect}\n#{sql}"
  end

  # MySQL 9 adds "x is not null" to the right side of INTERSECT and EXCEPT each time it creates the view
  def without_added_conditions(sql)
    return sql unless sql.match?(/ (?:intersect|except) /)

    sql.delete('()').gsub(/ (?:where|and) (?:(?! (?:and|or|where) ).)+? is not null(?= |$)/, '')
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

  def firing_order(connection, trigger)
    connection.select_value(<<~SQL.squish)
      SELECT ACTION_ORDER FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE() AND TRIGGER_NAME = #{connection.quote(trigger)}
    SQL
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

  # The columns of the primary key, or of the unique key the server uses for a missing one
  def row_order(connection, table)
    connection.select_values(<<~SQL.squish).join(', ')
      SELECT COLUMN_NAME FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = #{connection.quote(table)} AND COLUMN_KEY = 'PRI' ORDER BY ORDINAL_POSITION
    SQL
  end

  # MySQL 8 prints "CHARACTER SET x" before COLLATE only for columns whose
  # charset was spelled out (e.g. added by ALTER TABLE); the column is the same.
  def normalize(sql)
    # MariaDB 10 prints a binary default as raw bytes
    sql.scrub { |bytes| bytes.unpack1('H*') }
       .sub(/ AUTO_INCREMENT=\d+/, '')
       .sub(/ DEFINER=(["`])(?:(?!\1).|\1\1)*\1@(["`])(?:(?!\2).|\2\2)*\2/, '')
       .gsub(/ CHARACTER SET (\w+) (?=COLLATE \1_)/, ' ')
       .gsub(/ REFERENCES `[^`]+` \(.*?\)/, &:downcase) # as typed, until the key is created again
  end
end
