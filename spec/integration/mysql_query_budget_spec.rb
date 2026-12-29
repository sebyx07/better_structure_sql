# frozen_string_literal: true

require 'rails_helper'
require_relative '../support/query_log'

class QueryBudgetSpecRecord < ActiveRecord::Base
  self.abstract_class = true
end

# BSS_MYSQL_URL=mysql2://root:root@127.0.0.1:3306, a MySQL or a MariaDB, with DB_ADAPTER=mysql2 and
# BUNDLE_GEMFILE=gemfiles/matrix.gemfile. The other databases: query_budget_spec.rb.
#
# These servers tell the definition of an object in a query of its own. Everything else is asked once for all objects.
RSpec.describe 'Budget of a dump on MySQL and MariaDB' do
  let(:connection) { QueryBudgetSpecRecord.connection }
  let(:database)   { "bss_query_budget_#{SecureRandom.hex(4)}" }

  before do
    skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?

    QueryBudgetSpecRecord.establish_connection(ENV.fetch('BSS_MYSQL_URL'))
  end

  after do
    connection.execute("DROP DATABASE IF EXISTS #{database}") if ENV['BSS_MYSQL_URL'].present?
    QueryBudgetSpecRecord.remove_connection
  end

  # Each needs one of the queries that only some schemas need: values that a collation makes equal, a foreign key to a
  # table of another database, a view on a view, code with a collation of its own
  def objects(number)
    [
      "CREATE TABLE t#{number} (id int PRIMARY KEY, a int, x enum('e', 'é') COLLATE utf8mb4_bin, y enum('e', 'ß'), KEY k (a), UNIQUE KEY u (id, a), " \
      "CONSTRAINT own#{number} FOREIGN KEY (a) REFERENCES t#{number} (id), CONSTRAINT other#{number} FOREIGN KEY (a) REFERENCES #{database}_other.p (id))",
      "CREATE VIEW v#{number} AS SELECT a FROM t#{number}",
      "CREATE VIEW a#{number} AS SELECT a FROM v#{number}",
      "CREATE FUNCTION f#{number}() RETURNS int NO SQL RETURN 1",
      "CREATE PROCEDURE p#{number}() SELECT 1",
      "CREATE TRIGGER r#{number} BEFORE INSERT ON t#{number} FOR EACH ROW SET NEW.a = 1",
      "CREATE EVENT e#{number} ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' DO SELECT 1",
      *("CREATE SEQUENCE s#{number}" if connection.mariadb?)
    ]
  end

  # @return [Array(Array<String>, Array<String>)] The queries of one dump: SHOW CREATE statements, and all others
  def queries_of_dump(size, output)
    connection.execute("DROP DATABASE IF EXISTS #{database}")
    connection.execute("CREATE DATABASE #{database}")
    connection.execute("USE #{database}")
    (1..size).each { |number| objects(number).each { |sql| connection.execute(sql) } }

    Dir.mktmpdir do |directory|
      config = BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(directory, output) }
      QueryLog.record(connection) { BetterStructureSql::Dumper.new(config, connection).dump(store_version: false) }
              .partition { |sql| sql.b.start_with?('SHOW CREATE') }
    end
  end

  %w[structure.sql schema].each do |output|
    it "asks for the definition of each object once, and for the rest as often for 5 as for 50 objects (#{output})" do
      connection.execute("CREATE DATABASE #{database}_other")
      connection.execute("CREATE TABLE #{database}_other.p (id int PRIMARY KEY)")
      definitions, few = queries_of_dump(5, output)
      expect(definitions.uniq.size).to eq(5 * objects(0).size)
      expect(definitions).to eq(definitions.uniq)

      definitions, many = queries_of_dump(50, output)
      expect(definitions).to eq(definitions.uniq)
      expect(many.size).to eq(few.size), -> { "#{few.size} -> #{many.size} queries:\n#{many.map { |sql| sql.squish.truncate(200) }.join("\n")}" }
    ensure
      connection.execute("DROP DATABASE IF EXISTS #{database}")
      connection.execute("DROP DATABASE IF EXISTS #{database}_other")
    end
  end
end
