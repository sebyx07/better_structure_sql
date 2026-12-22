# frozen_string_literal: true

require_relative 'prepared_database'

# The SQL files of the PostgreSQL round-trip specs, and what two databases are compared by
module PostgresqlCatalog
  # Functions that print an expression or a statement from its parsed form
  DEPARSED = /\bpg_get_(?:viewdef|expr|constraintdef|indexdef|triggerdef|ruledef|functiondef|function_arguments|statisticsobjdef|partkeydef)(?<arguments>\((?:[^()]|\g<arguments>)*\))/

  module_function

  # SQL files of a spec directory in name order, without those whose first line
  # ("-- requires server_version_num >= 180000") asks for a newer server
  def sql_files(directory, connection)
    server_version = connection.select_value('SHOW server_version_num').to_i
    Dir[File.expand_path("../#{directory}/*.sql", __dir__)].map { |path| File.read(path) }
                                                           .reject { |sql| sql[/\A-- requires server_version_num >= (\d+)/, 1].to_i > server_version }
  end

  # Creates a database that holds the round-trip fixtures. They are loaded once per server, see PreparedDatabase.
  #
  # @param config [Hash] connection settings of any database on the server
  def create_fixture_database(config, database)
    fixtures = sql_files('fixtures/postgresql_round_trip', ActiveRecord::Base.connection)
    PreparedDatabase.create(config, database, name: 'round_trip', version: fixtures.join) do |template|
      PreparedDatabase.connect(template) { |connection| fixtures.each { |sql| connection.execute(sql) } }
    end
  end

  # Catalog facts a dump must preserve, one sorted text line per object. Every file
  # of spec/support/postgresql_fingerprint/ is one SELECT returning text lines.
  #
  # The server prints some expressions differently once its own output was loaded. Its deparsed output, and
  # nothing else in a line, is compared as stable_sql spells it. That hides no changed meaning: deparse_spec.rb
  # has the server itself confirm that both spellings are the same, for every text of the fixtures.
  def fingerprint(connection)
    sql_files('support/postgresql_fingerprint', connection).flat_map do |sql|
      connection.select_values(sql.gsub(DEPARSED) { |call| "(chr(1) || #{call} || chr(2))" })
    end.map { |line| line.gsub(/\u0001(.*?)\u0002/m) { stable(connection, Regexp.last_match(1)) } }.sort
  end

  # @param deparsed [String] Output of a pg_get_... function
  def stable(connection, deparsed)
    BetterStructureSql::Adapters::Registry.adapter_for(connection).send(:stable_sql, deparsed)
  end
end
