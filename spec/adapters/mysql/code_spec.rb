# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/better_structure_sql/adapters/mysql_adapter'

# Views, routines, triggers and events. The statements are what MySQL 8.4 and MariaDB 11.8 answer to SHOW CREATE.
RSpec.describe BetterStructureSql::Adapters::MysqlAdapter do
  let(:connection) { double('ActiveRecord::Connection') }
  let(:adapter)    { described_class.new(connection) }

  # What a Rails connection adds to it
  let(:mysql_mode)   { (described_class::MYSQL_DEFAULT_SQL_MODE + described_class::RAILS_SQL_MODE).join(',') }
  let(:mariadb_mode) { described_class::MARIADB_DEFAULT_SQL_MODE.join(',') }
  let(:unicode)      { 'utf8mb4_0900_ai_ci' }

  before do
    stub_server('8.4.3')
    allow(connection).to receive(:select_value).with("SELECT COLLATION(CONVERT('' USING utf8mb4))").and_return(unicode)
    stub_collations(unicode => 1)
    stub_connection_collation(unicode)
    allow(connection).to receive(:quote) { |value| "'#{value}'" }
    stub_remote_tables([])
    stub_views({})
  end

  def stub_remote_tables(names)
    allow(connection).to receive(:select_rows).with(/FROM information_schema.TABLES .* ENGINE IN \('CONNECT', 'FEDERATED'/).and_return(names.map { |name| [name, 'FEDERATED'] })
  end

  # Views of the database => their TABLE_COMMENT, where the server says that one is broken
  def stub_views(comments)
    allow(connection).to receive(:select_values).with(/FROM information_schema.VIEWS/).and_return(comments.keys)
    stub_rows(/SELECT TABLE_NAME, TABLE_COMMENT, CREATE_TIME FROM information_schema.TABLES/, comments.map { |name, comment| [name, comment, nil] })
  end

  def stub_server(version)
    allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return(version)
  end

  # Connection collations stored with the code of the database => number of objects
  def stub_collations(counts)
    stub_rows(/SELECT COLLATION_CONNECTION, COUNT\(\*\) FROM .* GROUP BY COLLATION_CONNECTION/, counts.to_a)
  end

  def stub_connection_collation(collation)
    allow(connection).to receive(:select_value).with('SELECT @@SESSION.collation_connection').and_return(collation)
  end

  def stub_rows(pattern, rows)
    allow(connection).to receive(:select_rows).with(pattern).and_return(rows)
  end

  describe '#load_sql_mode' do
    it 'is the default of the server with the flags of a Rails connection' do
      expect(adapter.load_sql_mode).to eq(mysql_mode)
      stub_server('11.8.2-MariaDB')
      expect(described_class.new(connection).load_sql_mode).to eq("#{mariadb_mode},STRICT_ALL_TABLES,NO_AUTO_VALUE_ON_ZERO")
    end
  end

  describe '#dump_header' do
    let(:no_checks) { 'SET foreign_key_checks = 0;' }

    before do
      allow(connection).to receive(:execute)
      allow(connection).to receive(:select_value).with('SELECT @@SESSION.character_set_client').and_return('utf8mb4')
      stub_rows(/TABLE_TYPE IN \('BASE TABLE', 'SYSTEM VERSIONED'\)/, [])
    end

    it 'names no collation for code that has the default of the server, whatever the connection has' do
      stub_connection_collation('utf8mb4_bin')

      expect(adapter.dump_header).to eq(no_checks)
    end

    it 'names none without views and stored code' do
      stub_collations({})

      expect(adapter.dump_header).to eq(no_checks)
    end

    it 'sets the collation most of the code was created under' do
      stub_collations('latin1_swedish_ci' => 5, 'utf8mb4_0900_ai_ci' => 1, 'utf8mb4_bin' => 3)

      expect(adapter.dump_header).to eq("SET collation_connection = 'utf8mb4_bin';\n#{no_checks}")
    end

    it 'counts no views and events the dump leaves out: the header would be another one after a load' do
      stub_collations('utf8mb4_bin' => 1)
      stub_views('v' => 'VIEW', 'w' => "View 'app.w' references invalid table(s) or column(s) or function(s)")
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE/, [])
      adapter.dump_header

      expect(connection).to have_received(:select_rows).with(
        /information_schema.VIEWS WHERE TABLE_SCHEMA = DATABASE\(\) AND TABLE_NAME NOT IN \('w'\) UNION .* AND NOT \(ON_COMPLETION = 'NOT PRESERVE' AND/
      )
    end

    it 'never sets utf8mb3, which would turn the emoji of a table default into a question mark' do
      stub_collations('utf8mb3_general_ci' => 5)

      expect(adapter.dump_header).to eq(no_checks)
    end
  end

  describe '#fetch_functions' do
    def definition_of(statement, sql_mode: mysql_mode, collation: unicode, name: 'r', comment: '')
      stub_rows(/SELECT ROUTINE_NAME, .* FROM information_schema.ROUTINES/, [[name, 'FUNCTION', comment, collation, sql_mode]])
      stub_rows("SHOW CREATE FUNCTION `#{name}`", [[name, sql_mode, statement]])
      adapter.fetch_functions(connection).sole[:definition]
    end

    it 'returns complete statements without the DEFINER' do
      expect(definition_of("CREATE DEFINER=`root`@`%` FUNCTION `r`() RETURNS int\nRETURN 1"))
        .to eq("CREATE FUNCTION `r`() RETURNS int\nRETURN 1;")
    end

    it 'strips the DEFINER from the header only, whatever the account is called' do
      body = "SELECT 'CREATE DEFINER=`a`@`b` PROCEDURE'"

      expect(definition_of("CREATE DEFINER=`o``dd`@`h``ost` PROCEDURE `r`()\n#{body}")).to eq("CREATE PROCEDURE `r`()\n#{body};")
      expect(definition_of("CREATE DEFINER=`role` AGGREGATE FUNCTION `r`(x INT) RETURNS int(11)\n#{body}"))
        .to eq("CREATE AGGREGATE FUNCTION `r`(x INT) RETURNS int(11)\n#{body};")
      expect(definition_of("CREATE PROCEDURE `r`()\n#{body}")).to eq("CREATE PROCEDURE `r`()\n#{body};")
    end

    it 'ends a body that closes with a line comment on the next line' do
      expect(definition_of("CREATE FUNCTION `r`() RETURNS int\nRETURN 1 -- one")).to eq("CREATE FUNCTION `r`() RETURNS int\nRETURN 1 -- one\n;")
      expect(definition_of("CREATE FUNCTION `r`() RETURNS int\nRETURN 1 # one; END")).to eq("CREATE FUNCTION `r`() RETURNS int\nRETURN 1 # one; END\n;")
    end

    it 'does so for every "#" or "--" in the last line, because a string may have started above it' do
      expect(definition_of("CREATE FUNCTION `r`() RETURNS text\nRETURN 'a\nb' -- it's done"))
        .to eq("CREATE FUNCTION `r`() RETURNS text\nRETURN 'a\nb' -- it's done\n;")
      expect(definition_of("CREATE FUNCTION `r`() RETURNS text\nRETURN '#'")).to eq("CREATE FUNCTION `r`() RETURNS text\nRETURN '#'\n;")
    end

    it 'creates a routine under the sql_mode it was written for' do
      statement = %(CREATE DEFINER="root"@"localhost" FUNCTION "r"("x;y" INT) RETURNS varchar(9) CHARSET utf8mb4\nRETURN "x;y" || '\\')

      expect(definition_of(statement, sql_mode: 'PIPES_AS_CONCAT,ANSI_QUOTES,NO_BACKSLASH_ESCAPES')).to eq(<<~'SQL'.chomp)
        SET @saved_sql_mode = @@sql_mode, sql_mode = 'PIPES_AS_CONCAT,ANSI_QUOTES,NO_BACKSLASH_ESCAPES';
        CREATE FUNCTION "r"("x;y" INT) RETURNS varchar(9) CHARSET utf8mb4
        RETURN "x;y" || '\';
        SET sql_mode = @saved_sql_mode;
      SQL
    end

    it 'names a routine as the catalog does: the server garbles the name and comment that came over a latin1 connection' do
      statement = "CREATE DEFINER=`root`@`%` FUNCTION `fÃ©`(`a` enum('COMMENT ''x''')) RETURNS int\n    COMMENT 'cÃ© ''q'''\nRETURN ' COMMENT ''y'''"

      expect(definition_of(statement, name: 'fé', comment: "cé 'q'"))
        .to eq("CREATE FUNCTION `fé`(`a` enum('COMMENT ''x''')) RETURNS int\n    COMMENT 'cé ''q'''\nRETURN ' COMMENT ''y''';")
    end

    it 'writes the comment the way its sql_mode reads it: the server always escapes backslashes and line breaks' do
      statement = %(CREATE FUNCTION "r"() RETURNS int\n    COMMENT 'a\\\\b\\nc ''d'''\nRETURN 1)
      comment = "a\\b\nc 'd'"

      expect(definition_of(statement, comment:, sql_mode: 'ANSI_QUOTES,NO_BACKSLASH_ESCAPES')).to include("COMMENT 'a\\b\nc ''d'''\nRETURN 1;")
      expect(definition_of(statement, comment:, sql_mode: 'ANSI_QUOTES')).to include("COMMENT 'a\\\\b\\nc ''d'''\nRETURN 1;")
    end

    it 'leaves out the query log tag Rails adds in development, and what the server drops at the end without one' do
      body = "CREATE PROCEDURE `r`()\nSELECT 1"
      tag = "/*application='Blog'*/"

      ["#{body} #{tag}", "#{body}\n #{tag}", "#{body};\n #{tag}", "#{body} /*application:Blog*/"].each { |statement| expect(definition_of(statement)).to eq("#{body};") }
      ["#{body} -- mine #{tag}", "#{body} -- mine; #{tag}"].each { |statement| expect(definition_of(statement)).to eq("#{body} -- mine\n;") }
      expect(definition_of("#{body} /* mine */ #{tag}")).to eq("#{body} /* mine */;")
    end

    it 'leaves a comment of the author alone' do
      ['SELECT 1 /* mine */', "SELECT 1 /*owner='me'*/", "SELECT '\n /*application=''Blog''*/'", 'SELECT 1 /* a /*application:Blog*/'].each do |body|
        expect(definition_of("CREATE PROCEDURE `r`()\n#{body}")).to eq("CREATE PROCEDURE `r`()\n#{body};")
      end
    end

    it 'ends a body once that MySQL keeps with its ";", because a comment stood behind it' do
      expect(definition_of("CREATE FUNCTION `r`() RETURNS text\nRETURN 2;")).to eq("CREATE FUNCTION `r`() RETURNS text\nRETURN 2;")
      expect(definition_of("CREATE FUNCTION `r`() RETURNS text\nRETURN '#';")).to eq("CREATE FUNCTION `r`() RETURNS text\nRETURN '#'\n;")
    end

    it 'leaves a body alone that has text like a comment, when the routine has none' do
      statement = "CREATE PROCEDURE `r`()\nCREATE TEMPORARY TABLE x (a int COMMENT 'a')"

      expect(definition_of(statement)).to eq("#{statement};")
    end

    it 'records a lenient sql_mode, which decides whether bad values raise' do
      expect(definition_of("CREATE PROCEDURE `r`()\nSELECT 1", sql_mode: '')).to start_with("SET @saved_sql_mode = @@sql_mode, sql_mode = '';\n")
    end

    it 'takes the sql_mode a load sets as given, in any order' do
      statement = "CREATE PROCEDURE `r`()\nSELECT 1"

      expect(definition_of(statement, sql_mode: mysql_mode.split(',').reverse.join(','))).to eq("#{statement};")
      expect(definition_of(statement, sql_mode: mariadb_mode)).to start_with('SET')
      stub_server('11.8.2-MariaDB')
      mode = "#{mariadb_mode},STRICT_ALL_TABLES,NO_AUTO_VALUE_ON_ZERO"
      expect(described_class.new(connection).send(:stored_settings, connection, unicode, mode)).to eq({})
    end

    # NO_AUTO_VALUE_ON_ZERO decides whether INSERT ... VALUES (0) into an AUTO_INCREMENT column stores 0
    it 'records the plain default of the server: code created outside Rails lacks the flags Rails adds' do
      plain = described_class::MYSQL_DEFAULT_SQL_MODE.join(',')

      expect(definition_of("CREATE PROCEDURE `r`()\nSELECT 1", sql_mode: plain)).to start_with("SET @saved_sql_mode = @@sql_mode, sql_mode = '#{plain}';\n")
    end

    it 'names the mode that MariaDB lists as INVALID_DATES as it is set' do
      expect(definition_of("CREATE PROCEDURE `r`()\nSELECT 1", sql_mode: 'INVALID_DATES,ANSI')).to include("sql_mode = 'ALLOW_INVALID_DATES,ANSI';\nCREATE")
      expect(definition_of("CREATE PROCEDURE `r`()\nSELECT 1", sql_mode: 'ALLOW_INVALID_DATES')).to include("sql_mode = 'ALLOW_INVALID_DATES';\nCREATE")
    end

    it 'creates a routine under its own collation when it is not the usual one: it decides what comparisons return' do
      expect(definition_of("CREATE FUNCTION `r`() RETURNS int\nRETURN 'a' = 'A'", collation: 'utf8mb4_bin')).to eq(<<~SQL.chomp)
        SET @saved_collation_connection = @@collation_connection, collation_connection = 'utf8mb4_bin';
        CREATE FUNCTION `r`() RETURNS int
        RETURN 'a' = 'A';
        SET collation_connection = @saved_collation_connection;
      SQL
    end

    it 'creates a routine under a non-Unicode connection, whose literals are in that character set' do
      expect(definition_of("CREATE FUNCTION `r`() RETURNS int\nRETURN LENGTH('é')", collation: 'latin1_swedish_ci')).to eq(<<~SQL.chomp)
        SET @saved_collation_connection = @@collation_connection, collation_connection = 'latin1_swedish_ci';
        CREATE FUNCTION `r`() RETURNS int
        RETURN LENGTH('é');
        SET collation_connection = @saved_collation_connection;
      SQL
    end

    it 'fetches a function and a procedure of the same name' do
      types = %w[FUNCTION PROCEDURE]
      stub_rows(/SELECT ROUTINE_NAME, ROUTINE_TYPE/, types.map { |type| ['same', type, '', unicode, mysql_mode] })
      types.each { |type| stub_rows("SHOW CREATE #{type} `same`", [['same', mysql_mode, "CREATE DEFINER=`root`@`%` #{type} `same` ..."]]) }

      expect(adapter.fetch_functions(connection)).to eq(
        types.map { |type| { schema: 'public', name: 'same', definition: "CREATE #{type} `same` ...;" } }
      )
    end

    it 'sets the sql_mode around every package, so that the loader finds its end' do
      types = ['PACKAGE', 'PACKAGE BODY']
      stub_rows(/SELECT ROUTINE_NAME, ROUTINE_TYPE/, types.map { |type| ['p', type, '', 'latin1_bin', mysql_mode] })
      stub_rows('SHOW CREATE PACKAGE `p`', [['p', mysql_mode, "CREATE DEFINER=`root`@`%` PACKAGE `p` FUNCTION f() RETURNS INT;\nEND"]])
      stub_rows('SHOW CREATE PACKAGE BODY `p`', [['p', mysql_mode, "CREATE DEFINER=`root`@`%` PACKAGE BODY `p` FUNCTION f() RETURNS INT RETURN 1;\nEND"]])

      expect(adapter.fetch_functions(connection).pluck(:definition)).to eq(
        ["PACKAGE `p` FUNCTION f() RETURNS INT;\nEND;", "PACKAGE BODY `p` FUNCTION f() RETURNS INT RETURN 1;\nEND;"].map do |package|
          'SET @saved_collation_connection = @@collation_connection, @saved_sql_mode = @@sql_mode, ' \
            "collation_connection = 'latin1_bin', sql_mode = '#{mysql_mode}';\n" \
            "CREATE #{package}\nSET collation_connection = @saved_collation_connection, sql_mode = @saved_sql_mode;"
        end
      )
    end

    it 'raises when SHOW CREATE hides the definition (missing privileges)' do
      expect { definition_of(nil) }.to raise_error(BetterStructureSql::Error, /SHOW CREATE FUNCTION `r` returned no definition.*privileges/)
    end
  end

  describe '#fetch_triggers' do
    def stub_triggers(statements)
      stub_rows(/SELECT TRIGGER_NAME, EVENT_MANIPULATION/,
                statements.keys.map.with_index(1) { |name, order| [name, 'INSERT', 'users', 'BEFORE', unicode, adapter.load_sql_mode, order] })
      statements.each { |name, statement| stub_rows("SHOW CREATE TRIGGER `#{name}`", [[name, mysql_mode, statement]]) }
    end

    it 'returns triggers in firing order' do
      stub_triggers('z_first' => 'CREATE DEFINER=`root`@`%` TRIGGER `z_first` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.a = 1',
                    'a_second' => 'CREATE DEFINER=`root`@`%` TRIGGER `a_second` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.b = 1')

      expect(adapter.fetch_triggers(connection)).to eq(
        [
          { table_name: 'users', name: 'z_first', event: 'INSERT', timing: 'BEFORE',
            definition: 'CREATE TRIGGER `z_first` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.a = 1;' },
          { table_name: 'users', name: 'a_second', event: 'INSERT', timing: 'BEFORE',
            definition: 'CREATE TRIGGER `a_second` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.b = 1;' }
        ]
      )
    end

    # Creating them in this order gives every event its triggers in the order they have now
    it 'counts a trigger for several events, which MariaDB 12 has, among those of its first one' do
      rows = [
        ['a', 'UPDATE', 'users', 'BEFORE', 3], ['b', 'INSERT', 'users', 'BEFORE', 3], ['c', 'INSERT,UPDATE', 'users', 'BEFORE', 2], ['d', 'INSERT', 'users', 'BEFORE', 1],
        ['e', 'DELETE', 'users', 'BEFORE', 1], ['f', 'INSERT', 'users', 'AFTER', 1], ['g', 'UPDATE,DELETE', 'users', 'BEFORE', 1], ['h', 'INSERT', 'Users', 'AFTER', 1],
        *(2..11).to_a.reverse.map { |order| ["e#{order}", 'DELETE', 'users', 'BEFORE', order] }
      ]
      stub_server('12.3.4-MariaDB')
      stub_rows(/SELECT TRIGGER_NAME, EVENT_MANIPULATION/, rows.map { |*row, order| [*row, unicode, mysql_mode, order] })
      rows.map(&:first).each { |name| stub_rows("SHOW CREATE TRIGGER `#{name}`", [[name, mysql_mode, "CREATE TRIGGER #{name} ..."]]) }

      expect(adapter.fetch_triggers(connection).pluck(:name)).to eq(%w[h d c b g a e] + (2..11).map { |order| "e#{order}" } + %w[f])
    end

    it 'leaves out triggers on tables of another server, which the dump does not have, and reports them' do
      stub_triggers('t' => 'CREATE TRIGGER `t` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.a = 1')
      stub_remote_tables(%w[users])
      allow(connection).to receive(:select_values).with(/FROM information_schema.TRIGGERS .* EVENT_OBJECT_TABLE IN \('users'\) ORDER BY TRIGGER_NAME/).and_return(%w[t])

      expect(adapter.fetch_triggers(connection)).to eq([])
      expect(adapter.send(:undumped_triggers, connection)).to eq([{ type: 'trigger', name: 't', reason: 'its table is not in the dump' }])
    end

    it 'names a trigger and its table as the catalog does on MySQL, which garbles both when they came over a latin1 connection' do
      stub_rows(/SELECT TRIGGER_NAME, EVENT_MANIPULATION/, [['té', 'INSERT', 'tablé', 'BEFORE', unicode, mysql_mode, 1]])
      stub_rows('SHOW CREATE TRIGGER `té`', [['té', mysql_mode, "CREATE DEFINER=`root`@`%` TRIGGER `tÃ©` BEFORE INSERT ON `tablÃ©` FOR EACH ROW SET NEW.`é` = 'é'"]])

      expect(adapter.fetch_triggers(connection).sole[:definition]).to eq("CREATE TRIGGER `té` BEFORE INSERT ON `tablé` FOR EACH ROW SET NEW.`é` = 'é';")
    end

    it 'leaves out the query log tag Rails adds' do
      stub_triggers('t' => "CREATE DEFINER=`root`@`%` TRIGGER `t` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.a = 1 /*application='Blog'*/")

      expect(adapter.fetch_triggers(connection).sole[:definition]).to eq('CREATE TRIGGER `t` BEFORE INSERT ON `users` FOR EACH ROW SET NEW.a = 1;')
    end

    it 'drops the database from the header MariaDB returns as it was typed' do
      stub_server('11.8.2-MariaDB')
      stub_triggers('a.b' => "CREATE DEFINER=`root`@`%` TRIGGER /* app.x */ IF NOT EXISTS app . `a.b` -- it's\n " \
                             "BEFORE INSERT ON `app`.users FOR EACH\n ROW SET NEW.a = app.next_id(), NEW.b = 'app.users FOR EACH ROW'")

      expect(adapter.fetch_triggers(connection).sole[:definition])
        .to eq("CREATE TRIGGER /* app.x */ IF NOT EXISTS `a.b` -- it's\n " \
               "BEFORE INSERT ON users FOR EACH\n ROW SET NEW.a = app.next_id(), NEW.b = 'app.users FOR EACH ROW';")
    end

    it 'drops it with the comments around the dot, and no comment or name before it' do
      stub_server('11.8.2-MariaDB')
      stub_triggers('t' => "CREATE DEFINER=`root`@`%` TRIGGER app/* it's */./* a.b */t -- c. d\n BEFORE /* e */ INSERT ON " \
                           "`app` -- f. g\n . # h\n users /* i */ FOR EACH ROW SET NEW.a = app /* j */ . next_id()")

      expect(adapter.fetch_triggers(connection).sole[:definition])
        .to eq("CREATE TRIGGER t -- c. d\n BEFORE /* e */ INSERT ON users /* i */ FOR EACH ROW SET NEW.a = app /* j */ . next_id();")
    end
  end

  describe '#fetch_events' do
    # Flags as the query computes them: starts when created, is over
    def stub_event(statement, time_zone: 'SYSTEM', flags: [0, 0], sql_mode: mysql_mode, named: ['e', ''])
      name, comment = named
      stub_rows(/SELECT EVENT_NAME, TIME_ZONE/, [[name, time_zone, *flags, comment, unicode, sql_mode]])
      stub_rows("SHOW CREATE EVENT `#{name}`", [[name, sql_mode, time_zone, statement]])
    end

    def definition
      adapter.fetch_events(connection).sole[:definition]
    end

    it 'returns the event in its own time zone, without the DEFINER' do
      stub_event("CREATE DEFINER=`root`@`%` EVENT `e` ON SCHEDULE EVERY '1:30' HOUR_MINUTE STARTS '2030-01-01 00:00:00' " \
                 "ENDS '2031-01-01 00:00:00' ON COMPLETION PRESERVE DISABLE COMMENT 'it''s' DO SELECT 1", time_zone: '+05:00')

      expect(adapter.fetch_events(connection)).to eq([{ name: 'e', definition: <<~SQL.chomp }])
        SET @saved_time_zone = @@time_zone, time_zone = '+05:00';
        CREATE EVENT `e` ON SCHEDULE EVERY '1:30' HOUR_MINUTE STARTS '2030-01-01 00:00:00' ENDS '2031-01-01 00:00:00' ON COMPLETION PRESERVE DISABLE COMMENT 'it''s' DO SELECT 1;
        SET time_zone = @saved_time_zone;
      SQL
    end

    it 'leaves out the query log tag Rails adds' do
      event = "EVENT `e` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' ON COMPLETION NOT PRESERVE ENABLE DO DELETE FROM t"
      stub_event("CREATE DEFINER=`root`@`%` #{event} /*application='Blog'*/")

      expect(definition).to include("\nCREATE #{event};\n")
    end

    it 'leaves out the STARTS the server filled in' do
      stub_event("CREATE DEFINER=`root`@`%` EVENT `e` ON SCHEDULE EVERY 1 DAY STARTS '2026-12-21 21:25:54' " \
                 "ON COMPLETION NOT PRESERVE ENABLE DO SELECT ' STARTS '", flags: [1, 0])

      expect(definition).to include("\nCREATE EVENT `e` ON SCHEDULE EVERY 1 DAY ON COMPLETION NOT PRESERVE ENABLE DO SELECT ' STARTS ';\n")
    end

    it 'skips an event that is over and would be dropped on creation' do
      stub_event("CREATE EVENT `e` ON SCHEDULE AT '2020-01-01 00:00:00' ON COMPLETION NOT PRESERVE ENABLE DO SELECT 1", flags: [0, 1])

      expect(adapter.fetch_events(connection)).to eq([])
    end

    it 'disables a preserved event that is over, as the server does' do
      stub_event("CREATE EVENT `e` ON SCHEDULE AT '2020-01-01 00:00:00' ON COMPLETION PRESERVE ENABLE DO SELECT 1", flags: [0, 1])

      expect(definition).to include("\nCREATE EVENT `e` ON SCHEDULE AT '2020-01-01 00:00:00' ON COMPLETION PRESERVE DISABLE DO SELECT 1;\n")
    end

    it 'takes the name and comment from the catalog, for the same reasons as those of a routine' do
      stub_event("CREATE DEFINER=`root`@`%` EVENT `eÃ©` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' ON COMPLETION NOT PRESERVE " \
                 "ENABLE COMMENT 'cÃ©\\\\' DO SELECT 'é COMMENT ''x'''", sql_mode: 'NO_BACKSLASH_ESCAPES', named: ['eé', 'cé\\'])

      expect(definition).to include("\nCREATE EVENT `eé` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' ON COMPLETION NOT PRESERVE " \
                                    "ENABLE COMMENT 'cé\\' DO SELECT 'é COMMENT ''x''';\n")
    end

    it 'combines the time zone with the sql_mode' do
      stub_event(%(CREATE EVENT `e` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' ON COMPLETION NOT PRESERVE ENABLE DO DELETE FROM "t"),
                 sql_mode: 'ANSI_QUOTES')

      expect(definition).to eq(<<~SQL.chomp)
        SET @saved_time_zone = @@time_zone, @saved_sql_mode = @@sql_mode, time_zone = 'SYSTEM', sql_mode = 'ANSI_QUOTES';
        CREATE EVENT `e` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' ON COMPLETION NOT PRESERVE ENABLE DO DELETE FROM "t";
        SET time_zone = @saved_time_zone, sql_mode = @saved_sql_mode;
      SQL
    end
  end

  describe '#fetch_sequences' do
    it "returns MariaDB's sequences as statements, which hold the start value and not the current one" do
      stub_server('11.8.2-MariaDB')
      sql = "CREATE SEQUENCE `ids` start with 10 minvalue 1 maxvalue 1000 increment by 5 nocache cycle ENGINE=InnoDB COMMENT='a'"
      allow(connection).to receive(:select_values).with(/TABLE_TYPE = 'SEQUENCE'/).and_return(['ids'])
      stub_rows('SHOW CREATE SEQUENCE `ids`', [['ids', sql]])

      expect(adapter.supports_sequences?).to be true
      expect(adapter.fetch_sequences(connection)).to eq([{ schema: 'public', name: 'ids', sql: }])
    end

    it 'returns nothing on MySQL, which has none' do
      expect(adapter.supports_sequences?).to be false
      expect(adapter.fetch_sequences(connection)).to eq([])
    end
  end

  describe '#fetch_views' do
    before { stub_views('v' => 'VIEW') }

    # View name => TABLE_COMMENT, where the server says what is wrong with a view
    def view_from(statement, collation: unicode)
      stub_rows(/SELECT TABLE_NAME, CHECK_OPTION/, [['v', 'NONE', 'YES', collation, 'app']])
      stub_rows('SHOW CREATE VIEW `v`', [['v', statement, 'utf8mb4', collation]])
      adapter.fetch_views(connection).sole
    end

    it 'returns statement, query and options of a view' do
      select = "select `t`.`id` AS `id` from `t` where (`t`.`name` <> 'a') WITH CASCADED CHECK OPTION"

      expect(view_from("CREATE ALGORITHM=UNDEFINED DEFINER=`root`@`%` SQL SECURITY DEFINER VIEW `v` AS #{select}")).to eq(
        schema: 'public', name: 'v', sql: "CREATE OR REPLACE VIEW `v` AS\n#{select}", definition: select, check_option: 'NONE', updatable: true
      )
    end

    it 'writes only the attributes that are not the default' do
      select = "select `t`.`id` AS `id` from `t` where (`t`.`name` = ' AS b')"

      expect(view_from("CREATE ALGORITHM=UNDEFINED DEFINER=`root`@`%` SQL SECURITY DEFINER VIEW `v` AS #{select}"))
        .to include(definition: select, sql: "CREATE OR REPLACE VIEW `v` AS\n#{select}")
      expect(view_from("CREATE ALGORITHM=TEMPTABLE DEFINER=`o``dd`@`h``ost` SQL SECURITY INVOKER VIEW `v` (`a) AS b`,`c``d`) AS #{select}"))
        .to include(definition: select, sql: "CREATE OR REPLACE ALGORITHM = TEMPTABLE SQL SECURITY INVOKER VIEW `v` (`a) AS b`,`c``d`) AS\n#{select}")
    end

    it 'keeps the kinds of views MySQL 9 has' do
      duality = "select json_duality_object('_id':`t`.`id`) AS `Name_exp_1` from `t`"
      select = 'select `t`.`id` AS `id` from `t`'

      expect(view_from("CREATE ALGORITHM=UNDEFINED DEFINER=`root`@`%` SQL SECURITY INVOKER JSON RELATIONAL DUALITY VIEW `v` AS #{duality}")[:sql])
        .to eq("CREATE OR REPLACE SQL SECURITY INVOKER JSON RELATIONAL DUALITY VIEW `v` AS\n#{duality}")
      expect(view_from("CREATE ALGORITHM=TEMPTABLE MATERIALIZED /*(BY ENGINE=UNKNOWN)*/ DEFINER=`root`@`%` SQL SECURITY INVOKER VIEW `v` AS #{select}")[:sql])
        .to eq("CREATE OR REPLACE ALGORITHM = TEMPTABLE MATERIALIZED SQL SECURITY INVOKER VIEW `v` AS\n#{select}")
    end

    it 'creates a view of a non-Unicode connection under that connection' do
      expect(view_from("CREATE VIEW `v` AS select length('é') AS `n`", collation: 'latin1_swedish_ci')[:sql]).to eq(<<~SQL.chomp.delete_suffix(';'))
        SET @saved_collation_connection = @@collation_connection, collation_connection = 'latin1_swedish_ci';
        CREATE OR REPLACE VIEW `v` AS
        select length('é') AS `n`;
        SET collation_connection = @saved_collation_connection;
      SQL
    end

    # The query is what MariaDB 11.8 answers for a view that reads JSON_TABLE and another database
    it 'drops the dumped database from tables, columns, functions and sequences, and no other name' do
      select = <<~SQL.tr("\n", ' ')
        select `app`.`t`.`id` AS `id`,`app`.`f`(`x`.`app`) AS `f`,`other`.`g`() AS `g`,setval(`app`.`s`,5,1,0) AS `n`,lastval(`other`.`s`) AS `l`,
        'from `app`.`t`' AS `text` from ((`app`.`t` join JSON_TABLE(`app`.`t`.`body`, '$[*]' COLUMNS (`a` int(11) PATH '$.a')) `jt`)
        join `other`.`t` `x` on(`other`.`t`.`id` = `app`.`t`.`id`)) where `app`.`t`.`id` in (select `app`.`u`.`id` from `app`.`u`)
      SQL

      expect(view_from("CREATE VIEW `v` AS #{select}")[:definition]).to eq(<<~SQL.tr("\n", ' '))
        select `t`.`id` AS `id`,`f`(`x`.`app`) AS `f`,`other`.`g`() AS `g`,setval(`s`,5,1,0) AS `n`,lastval(`other`.`s`) AS `l`,
        'from `app`.`t`' AS `text` from ((`t` join JSON_TABLE(`t`.`body`, '$[*]' COLUMNS (`a` int(11) PATH '$.a')) `jt`)
        join `other`.`t` `x` on(`other`.`t`.`id` = `t`.`id`)) where `t`.`id` in (select `u`.`id` from `u`)
      SQL
    end

    it 'keeps the qualifier after a FROM that belongs to EXTRACT or TRIM, whatever surrounds it' do
      select = 'select (select max(`u`.`id`) from `u` where extract(year from `app`.`created_at`) = 2020) AS `m`,' \
               "trim(both concat('(',`u`.`a(`) from `app`.`name`) AS `n` from (`app` join `u` on(trim(`app`.`select`) = 1))"

      expect(view_from("CREATE VIEW `v` AS #{select}")[:definition]).to eq(select)
      expect(view_from("CREATE VIEW `v` AS #{select.gsub('`app`.', '`app`.`app`.').sub('(`app` join', '(`app`.`app` join')}")[:definition]).to eq(select)
      expect(view_from('CREATE VIEW `v` AS select 1 from (((select extract(day from `app`.`t`.`d`) from `app`.`t`)))')[:definition])
        .to eq('select 1 from (((select extract(day from `t`.`d`) from `t`)))')
    end

    it 'keeps the qualifier of a column when the table or alias is named like the database' do
      select = 'select `app`.`id` AS `id` from `app` where `app`.`id` > 1'

      expect(view_from("CREATE VIEW `v` AS #{select}")[:definition]).to eq(select)
    end

    it 'keeps it after a STRAIGHT_JOIN that belongs to SELECT, and drops it after one that joins' do
      select = 'select straight_join `app`.`id` AS `id`,(select straight_join `app`.`id` + 1 from `u`) AS `n` from (`t` `app` straight_join `u`)'

      expect(view_from("CREATE VIEW `v` AS #{select.sub('straight_join `u`', 'straight_join `app`.`u`')}")[:definition]).to eq(select)
    end

    it 'leaves out a view that reads something that was dropped and those created on top of it, and reports them' do
      stub_views('a_reads_w' => 'VIEW', 'v' => 'VIEW', 'w' => "View 'app.w' references invalid table(s) or column(s) or function(s)")
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE/, [%w[a_reads_w w], %w[v users]])
      stub_rows(/SELECT TABLE_NAME, CHECK_OPTION/, %w[a_reads_w v w].map { |name| [name, 'NONE', 'YES', unicode, 'app'] })
      stub_rows('SHOW CREATE VIEW `v`', [['v', 'CREATE VIEW `v` AS select 1 AS `1`']])

      expect(adapter.fetch_views(connection).pluck(:name)).to eq(%w[v])
      expect(adapter.send(:undumped_views, connection)).to eq(
        %w[a_reads_w w].map { |name| { type: 'view', name:, reason: 'reads a table, column or function that does not exist', fix: 'Repair or drop it' } }
      )
    end

    it 'leaves out views that read a table of another server, through other views as well' do
      names = %w[a_through b_remote c_local]
      stub_views(names.index_with('VIEW'))
      stub_remote_tables(%w[remote_users])
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE/, [%w[a_through b_remote], %w[b_remote remote_users], %w[c_local users]])
      stub_rows(/SELECT TABLE_NAME, CHECK_OPTION/, names.map { |name| [name, 'NONE', 'YES', unicode, 'app'] })
      stub_rows('SHOW CREATE VIEW `c_local`', [['c_local', 'CREATE VIEW `c_local` AS select 1 AS `1`']])

      expect(adapter.fetch_views(connection).pluck(:name)).to eq(%w[c_local])
      expect(adapter.send(:undumped_views, connection)).to eq(
        %w[a_through b_remote].map { |name| { type: 'view', name:, reason: 'reads a table that is not in the dump' } }
      )
    end

    # Anything quadratic takes minutes
    it 'finds any number of views that read a table of another server' do
      dependencies = 20_000.times.to_h { |i| ["relation:v#{i}", ["relation:#{i.even? ? 'remote_users' : "v#{i - 1}"}", 'relation:users']] }
      allow(adapter).to receive(:fetch_dependencies).and_return(dependencies)

      expect(adapter.send(:views_reading, connection, %w[remote_users])).to match_array(Array.new(20_000) { |i| "v#{i}" })
    end

    # MariaDB opens every table the query about broken views can match, and fails when the other server is down
    it 'does not make the server open a table of another server' do
      stub_views('b_remote' => 'VIEW', 'c_local' => 'VIEW')
      stub_remote_tables(%w[remote_users])
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE/, [%w[b_remote remote_users]])

      adapter.send(:unloadable_views, connection)
      expect(connection).to have_received(:select_rows).with(/CREATE_TIME .* AND TABLE_NAME IN \('c_local'\)/)
    end

    it 'writes bytes that are not text in hex, which the server prints as they are' do
      expect(view_from("CREATE VIEW `v` AS select (_binary'\\0\xFF''\\\\' & `t`.`é`) AS `x`,'é' AS `y` from `t`".b)[:definition])
        .to eq("select (_binary x'00ff275c' & `t`.`é`) AS `x`,'é' AS `y` from `t`")
    end

    it 'writes a condition once that MySQL 9 adds to the right side of INTERSECT and EXCEPT whenever the view is created' do
      added = '(`u`.`id` is not null)'
      definition = ->(where) { view_from("CREATE VIEW `v` AS select `t`.`id` AS `id` from `t` intersect select `u`.`id` AS `id` from `u` where #{where}")[:definition] }

      expect(definition.call("(#{added} and #{added})")).to end_with("where #{added}")
      expect(definition.call("((`u`.`m` > 1) and #{added} and #{added} and #{added})")).to end_with("where ((`u`.`m` > 1) and #{added})")
      pair = "#{added} and ((`u`.`m` + 1) is not null)"
      expect(definition.call("(#{pair} and #{pair})")).to end_with("where (#{pair})")
      expect(definition.call("(#{pair})")).to end_with("where (#{pair})")
      expect(definition.call("((`u`.`s` <> '#{added} and #{added}') and #{added})")).to end_with("where ((`u`.`s` <> '#{added} and #{added}') and #{added})")
    end

    it 'raises on a statement it does not understand' do
      expect { view_from('CREATE SOMETHING `v`') }.to raise_error(BetterStructureSql::Error, /Unable to parse definition of view v: CREATE SOMETHING/)
    end
  end

  describe 'the order of names' do
    # By bytes. The catalogs answer é with e or behind z, "_" before or after the letters, and Zoe behind the others
    let(:names)    { %w[Zoe _x a_b ab zed é] }
    let(:shuffled) { %w[é zed ab _x Zoe a_b] }

    before do
      stub_views(names.index_with('VIEW'))
      stub_rows(/SELECT TABLE_NAME, CHECK_OPTION/, shuffled.map { |name| [name, 'NONE', 'YES', unicode, 'app'] })
      stub_rows(/SELECT ROUTINE_NAME, ROUTINE_TYPE/, shuffled.product(%w[PROCEDURE FUNCTION]).map { |name, type| [name, type, '', unicode, mysql_mode] })
      stub_rows(/SELECT EVENT_NAME, TIME_ZONE/, shuffled.map { |name| [name, 'SYSTEM', 0, 0, '', unicode, mysql_mode] })
      stub_rows(/SELECT TRIGGER_NAME, EVENT_MANIPULATION/, shuffled.map { |name| ['t', 'INSERT', name, 'BEFORE', unicode, mysql_mode, 1] })
      allow(connection).to receive(:select_rows).with(/\ASHOW CREATE/) do |sql|
        kind, name = sql.match(/\ASHOW CREATE (\w+) (.*)/).captures
        [kind == 'VIEW' ? [name, "CREATE VIEW #{name} AS select 1 AS `1`"] : [name, mysql_mode, *('SYSTEM' if kind == 'EVENT'), "CREATE #{kind} #{name} ..."]]
      end
    end

    %w[8.4.3 11.8.2-MariaDB].each do |version|
      it "does not depend on the catalog of #{version}" do
        stub_server(version)

        expect(adapter.fetch_views(connection).pluck(:name)).to eq(names)
        expect(adapter.fetch_events(connection).pluck(:name)).to eq(names)
        expect(adapter.fetch_triggers(connection).pluck(:table_name)).to eq(names)
        expect(adapter.fetch_functions(connection).map { |routine| routine[:definition][/CREATE \w+ `[^`]+`/] })
          .to eq(names.flat_map { |name| ["CREATE FUNCTION `#{name}`", "CREATE PROCEDURE `#{name}`"] })
      end
    end

    it 'gives way where a view reads another one' do
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE/, [%w[_x zed], %w[zed é]])
      entries = names.map { |name| BetterStructureSql::CreationOrder::Entry.new(key: "relation:#{name}", kind: :views, statement: nil, needs: []) }

      sorted = BetterStructureSql::CreationOrder.for(adapter, connection).sort(entries)
      expect(sorted.map { |entry| entry.key.delete_prefix('relation:') }).to eq(%w[Zoe é zed _x a_b ab])
    end
  end

  describe '#fetch_dependencies' do
    it 'asks MySQL which relations a view reads' do
      stub_rows(/FROM information_schema.VIEW_TABLE_USAGE .* ORDER BY VIEW_NAME, TABLE_NAME/, [%w[a_top m_middle], %w[a_top users], %w[m_middle z_base]])

      expect(adapter.fetch_dependencies(connection))
        .to eq('relation:a_top' => %w[relation:m_middle relation:users], 'relation:m_middle' => %w[relation:z_base])
    end

    # The definitions are what MariaDB 11.8 answers
    def dependencies_on_mariadb(definitions)
      stub_server('11.8.2-MariaDB')
      stub_rows(/VIEW_DEFINITION FROM information_schema.VIEWS .* ORDER BY TABLE_NAME/, definitions.map { |name, select| [name, 'app', select] })
      adapter.fetch_dependencies(connection)
    end

    it 'finds them in the definition on MariaDB: joins, subqueries and common table expressions' do
      select = <<~SQL.tr("\n", ' ')
        with cte as (select `a`.`id` AS `id` from `app`.`a`)select straight_join `app`.`users`.`id` AS `id` from
        (((`app`.`users` join `other`.`orders` on(`app`.`users`.`id` = `other`.`orders`.`id`)) left join
        (select `m_middle`.`id` AS `id` from `app`.`m_middle`) `s` on(`s`.`id` = `app`.`users`.`id`)) straight_join `app`.`b`)
        where exists(select 1 from `app`.`z``base` limit 1) and `app`.`users`.`id` in (select `cte`.`id` from `cte`)
      SQL

      expect(dependencies_on_mariadb('a_top' => select))
        .to eq('relation:a_top' => %w[relation:a relation:users relation:m_middle relation:b relation:z`base])
    end

    it 'ignores a column alias or qualifier named like another view on MariaDB' do
      expect(
        dependencies_on_mariadb(
          'a' => 'select `u`.`id` AS `id`,`u`.`name` AS `b` from `app`.`users` `u`',
          'b' => 'select `x`.`id` AS `id` from `app`.`a` `x` join `app`.`users` where `app`.`users`.`id` = `x`.`id`'
        )
      ).to eq('relation:a' => %w[relation:users], 'relation:b' => %w[relation:a relation:users])
    end

    it 'ignores what looks like a relation in a string, a name, a column after STRAIGHT_JOIN or a call on MariaDB' do
      expect(
        dependencies_on_mariadb(
          'a' => "select 'from `app`.`b`' AS `from ``app``.``c```,'it''s \\' join `app`.`d`' AS `s` from `app`.`users`",
          'b' => 'select straight_join `app`.`e` AS `e`,extract(year from `app`.`f`) AS `y`,`app`.`g`(1) AS `g` from `app`.`users` `app`',
          'c' => "select 'from `app`.`b`' AS `s`"
        )
      ).to eq('relation:a' => %w[relation:users], 'relation:b' => %w[relation:users])
    end
  end
end
