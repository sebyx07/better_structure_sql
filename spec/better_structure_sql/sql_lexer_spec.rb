# frozen_string_literal: true

require 'spec_helper'
require 'open3'

RSpec.describe BetterStructureSql::SqlLexer do
  def split(sql, dialect)
    described_class.new(sql, dialect:).statements.map(&:text)
  end

  # Each statement must come back whole when it stands between two others
  def expect_whole(dialect, *statements)
    all = ['SELECT 1;', *statements, 'SELECT 2;']
    expect(split(all.join("\n\n"), dialect)).to eq(all)
  end

  %i[postgresql mysql sqlite].each do |dialect|
    context "with any dialect (#{dialect})" do
      it 'returns the text and the line of each statement, without the comments before it' do
        sql = "-- Tables\n\nCREATE TABLE a (\n  id int\n);\n/* block\n */ SELECT 1; SELECT 2\n;\n\n-- end\n"

        expect(described_class.new(sql, dialect:).statements.map(&:to_h)).to eq(
          [
            { text: "CREATE TABLE a (\n  id int\n);", line: 3 },
            { text: 'SELECT 1;', line: 7 },
            { text: "SELECT 2\n;", line: 7 }
          ]
        )
      end

      it 'yields nothing for comments, whitespace and empty statements' do
        texts = ['', " \n\t", '-- only a comment', "/* a; b */\n-- c;\n", ";;\n;"]

        expect(texts.flat_map { |sql| split(sql, dialect) }).to eq([])
      end

      it 'leaves a comment without an end for the server to refuse: the file may be cut off' do
        expect(split("SELECT 1;\n/* a; b\n", dialect)).to eq(['SELECT 1;', '/* a; b'])
      end

      it 'keeps a last statement that has no ";"' do
        expect(split("SELECT 1;\nSELECT 2 \n\n", dialect)).to eq(['SELECT 1;', 'SELECT 2'])
        expect(split("SELECT 1; SELECT 'open; \n", dialect)).to eq(['SELECT 1;', "SELECT 'open;"])
      end

      it 'ignores a ";" inside strings, quoted identifiers and comments' do
        expect_whole(
          dialect,
          "SELECT 'a;b', 'it''s;', ';''';",
          'SELECT 1 AS "a;""b";',
          "SELECT 1 -- not; here\n  + 2 /* nor; 'here */;",
          "INSERT INTO v VALUES ('line;\n-- text;\n');"
        )
      end

      it 'splits text with characters that are invalid in its encoding' do
        expect(split("SELECT 'é;\xFF';SELECT 'ü;';", dialect)).to eq(["SELECT 'é;\xFF';", "SELECT 'ü;';"])
      end

      it 'treats minus, slash and colon as operators' do
        expect_whole(dialect, 'SELECT 1 - 2 / 3;', 'SELECT 1-2;')
      end
    end
  end

  it 'works without any gem: tools that must not boot Rails load this file alone' do
    path = File.expand_path('../../lib/better_structure_sql/sql_lexer.rb', __dir__)
    script = <<~RUBY
      %i[postgresql mysql sqlite].each do |dialect|
        sql = %q(SET sql_mode = 'ANSI_QUOTES'; /* a */ CREATE TRIGGER t BEGIN SELECT "b;", 'c;'; END; SELECT 1)
        print BetterStructureSql::SqlLexer.new(sql, dialect: dialect).statements.size
      end
    RUBY

    output, status = Open3.capture2e({ 'RUBYOPT' => nil }, RbConfig.ruby, '--disable-gems', '-r', path, '-e', script)

    expect([output, status.success?]).to eq(['433', true])
  end

  it 'refuses an unknown dialect' do
    expect { described_class.new('', dialect: :oracle) }.to raise_error(KeyError)
  end

  describe '#fragments' do
    it 'splits the text into statements and what is between them, losing nothing' do
      sql = "-- a\nSELECT 1;  \n\n\nSELECT 2; -- c\n"
      fragments = described_class.new(sql).fragments

      expect(fragments.map { |gap, statement| [gap, statement&.text] })
        .to eq([["-- a\n", 'SELECT 1;'], ["  \n\n\n", 'SELECT 2;'], [" -- c\n", nil]])
    end
  end

  describe 'PostgreSQL' do
    it 'keeps dollar-quoted bodies whole, whatever their tag' do
      expect_whole(
        :postgresql,
        "CREATE FUNCTION f() RETURNS void AS $$\nBEGIN\n  PERFORM 1;\n  -- it's;\nEND;\n$$ LANGUAGE plpgsql;",
        'CREATE FUNCTION g() RETURNS text AS $function$ SELECT $$;$$ || $f$;$f$; $function$ LANGUAGE sql;',
        'DO $été_1$ BEGIN NULL; END $été_1$;'
      )
    end

    it 'does not read positional parameters and identifiers with "$" as dollar quotes' do
      expect(split('PREPARE p AS SELECT $1; SELECT a$b$ FROM t; SELECT c$b$;', :postgresql))
        .to eq(['PREPARE p AS SELECT $1;', 'SELECT a$b$ FROM t;', 'SELECT c$b$;'])
    end

    it 'applies backslash escapes in E strings only' do
      expect_whole(
        :postgresql,
        "SELECT E'it\\'s; ''quoted\\\\';",
        "SELECT e'\\\\', 'x;';",
        "SELECT 'C:\\', 'x;';",
        "SELECT U&'\\0441', 'x;';",
        "SELECT * FROM price'\\', 'x;';"
      )
    end

    it 'nests block comments' do
      expect_whole(:postgresql, 'SELECT /* a /* b; */ c; */ 1;')
    end

    it 'keeps BEGIN ATOMIC bodies whole' do
      expect_whole(
        :postgresql,
        <<~SQL.strip,
          CREATE OR REPLACE FUNCTION public.f(a integer DEFAULT CASE WHEN true THEN 1 ELSE 2 END)
           RETURNS integer
           LANGUAGE sql
          BEGIN ATOMIC
           INSERT INTO t (a) VALUES (f.a);
           SELECT CASE WHEN (f.a > 1) THEN CASE f.a WHEN 2 THEN 'END;' END ELSE 'x' END AS "end", 1 AS end;
           -- END;
          END;
        SQL
        "CREATE PROCEDURE p()\nLANGUAGE sql\nBEGIN ATOMIC\nEND;",
        "CREATE FUNCTION g() RETURNS int\n LANGUAGE sql\n RETURN CASE WHEN true THEN 1 END;"
      )
    end

    it 'reads comments between keywords as whitespace' do
      expect_whole(
        :postgresql,
        "CREATE /* a; */ OR REPLACE -- b;\n FUNCTION f() RETURNS int LANGUAGE sql BEGIN /* body\n */ ATOMIC SELECT 1; END;",
        "CREATE PROCEDURE p() LANGUAGE sql BEGIN -- body\n ATOMIC SELECT 1; END;"
      )
    end

    it 'keeps the statements of a rule together' do
      expect_whole(
        :postgresql,
        "CREATE RULE r AS\n    ON INSERT TO v DO INSTEAD ( INSERT INTO a (x)\n  VALUES (new.x);\n INSERT INTO b (x) VALUES (')');\n);"
      )
    end

    it 'reads BEGIN and END as transaction commands outside routines' do
      expect(split('BEGIN; CREATE TABLE a (); END; COMMIT;', :postgresql))
        .to eq(['BEGIN;', 'CREATE TABLE a ();', 'END;', 'COMMIT;'])
    end
  end

  describe 'MySQL' do
    it 'applies backslash escapes in both kinds of strings, not in backticks' do
      expect_whole(:mysql, "SELECT 'it\\'s;', \"a\\\";\", 'x\\\\';", 'SELECT `a\\` AS `b``;`;')
    end

    it 'knows # comments and needs a space after --' do
      expect_whole(:mysql, "SELECT 1 # not; it's here\n + 1;", "SELECT 5--1, 'x';")
      expect(split("# a;\nSELECT 1;", :mysql)).to eq(['SELECT 1;'])
    end

    it 'keeps conditional comments, which are code' do
      expect_whole(
        :mysql,
        "/*!40101 SET NAMES 'a*/;' */;",
        '/*M!100100 SELECT 1; /* nested; */ SELECT 2 */;',
        'CREATE TABLE t (id int) /*!50100 PARTITION BY HASH (id) */;'
      )
    end

    it 'keeps BEGIN ... END bodies whole, nested and labelled' do
      expect_whole(
        :mysql,
        <<~SQL.strip,
          CREATE DEFINER=`root`@`%` PROCEDURE `bump`(IN `begin` INT, end INT)
          outer_block: BEGIN
            DECLARE done INT DEFAULT 0;
            DECLARE EXIT HANDLER FOR SQLSTATE '23000', NOT FOUND BEGIN
              SET done = 1;
            END;
            inner_block: BEGIN
              UPDATE accounts SET quantity = quantity + 1 WHERE id = account;
            END inner_block;
            BEGIN END;
          END outer_block;
        SQL
        "CREATE TRIGGER `t` BEFORE INSERT ON `a` FOR EACH ROW BEGIN SET NEW.a = 'x;'; END;",
        'CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO BEGIN DELETE FROM a; DELETE FROM b; END;',
        'CREATE PROCEDURE q() BEGIN WHILE x DO SET x = 0; END /* of the loop */ WHILE; SELECT 1; END;'
      )
    end

    it 'follows control flow, with and without a BEGIN around it' do
      control_flow = [
        'IF a = 1 THEN SELECT 1; ELSEIF a = 2 THEN SELECT 2; ELSE SELECT 3; END IF',
        'IF (a = 1) THEN SELECT IF(a, 1, 2); IF b THEN SELECT 1; END IF; END IF',
        "CASE a WHEN 1 THEN SELECT 1; WHEN 2 THEN SELECT CASE WHEN a THEN 'END;' END; ELSE BEGIN END; END CASE",
        'l: LOOP SET a = a + 1; IF a > 3 THEN LEAVE l; END IF; END LOOP l',
        'WHILE a < CASE WHEN b THEN 1 ELSE 2 END DO SET a = REPEAT(a, 2); END WHILE',
        "REPEAT\n SET a = 1; SET b = 2; UNTIL a > CASE b WHEN 1 THEN 2 END END REPEAT",
        'FOR i IN 1..3 DO SELECT i; SELECT 2; END FOR'
      ]

      control_flow.each do |body|
        expect_whole(
          :mysql,
          "CREATE PROCEDURE p(a int) #{body};",
          "CREATE PROCEDURE p(a int)\nBEGIN\n  #{body};\n  SELECT 1;\nEND;"
        )
      end
    end

    it 'ends a single-statement body at its ";"' do
      expect_whole(
        :mysql,
        'CREATE FUNCTION f(a int) RETURNS int DETERMINISTIC RETURN CASE WHEN a THEN IF(a, 1, 2) ELSE 3 END;',
        'CREATE TRIGGER t BEFORE INSERT ON a FOR EACH ROW SET NEW.a = CASE NEW.b WHEN 1 THEN 2 END;',
        "CREATE PROCEDURE p() COMMENT 'BEGIN' SELECT 1;",
        'CREATE PROCEDURE p() CREATE TABLE IF NOT EXISTS a (id int);'
      )
    end

    it 'does not take columns named begin and end for block keywords' do
      expect_whole(
        :mysql,
        <<~SQL.strip,
          CREATE PROCEDURE shifts(begin int, end int)
          BEGIN
            SELECT begin, end FROM shifts WHERE begin > 1 AND end < 5;
            SELECT s.begin, s.end, @end FROM shifts s ORDER BY end;
          END;
        SQL
        'CREATE PROCEDURE p() SELECT begin FROM shifts;',
        'CREATE FUNCTION f(begin int) RETURNS int DETERMINISTIC RETURN begin + 1;',
        'CREATE FUNCTION f(begin int) RETURNS int DETERMINISTIC RETURN 1 + begin IS NULL;',
        'CREATE PROCEDURE p() SELECT begin - 1 FROM shifts;',
        'CREATE PROCEDURE p(a int DEFAULT (SELECT 1)) BEGIN SELECT a; END;',
        'CREATE FUNCTION f(begin int) RETURNS int BEGIN DECLARE EXIT HANDLER FOR NOT FOUND RETURN begin + 1; RETURN begin + 2; END;'
      )
    end

    it 'reads a line-ending ";" and a lone END inside strings and CASE as text' do
      expect_whole(
        :mysql,
        "CREATE PROCEDURE p()\nBEGIN\n  SELECT 'a;\nEND;\n';\n  SELECT CASE\n    WHEN 1 THEN 2\n  END\n  ;\nEND;"
      )
    end

    it 'reads backslashes by the sql_mode a dump sets for one object' do
      expect_whole(
        :mysql,
        'SET @saved_collation_connection = @@collation_connection, @saved_sql_mode = @@sql_mode, ' \
        "collation_connection = 'latin1_swedish_ci', sql_mode = 'ANSI_QUOTES,NO_BACKSLASH_ESCAPES';",
        "CREATE PROCEDURE p()\nBEGIN\n  DECLARE \"a\\\" VARCHAR(10) DEFAULT 'C:\\';\n  SELECT \"a\\\" || 'D:\\', 'it''s;\\';\nEND;",
        'SET collation_connection = @saved_collation_connection, sql_mode = @saved_sql_mode;',
        "SELECT 'it\\'s;', \"a\\\";\";",
        "/*!50003 SET sql_mode = 'NO_BACKSLASH_ESCAPES' */;",
        "SELECT 'a\\';",
        "SET SESSION sql_mode = '';",
        "SELECT 'a\\';';"
      )
    end

    it 'returns to the sql_mode a variable has saved' do
      expect_whole(
        :mysql,
        "SET sql_mode = 'NO_BACKSLASH_ESCAPES';",
        '/*!50003 SET @OLD_SQL_MODE=@@SQL_MODE, SQL_MODE=\'ANSI_QUOTES\' */;',
        "SET @saved_sql_mode = @@sql_mode, sql_mode = '';",
        "SELECT 'it\\'s;', \"a\\\";\";",
        'SET sql_mode = @saved_sql_mode;',
        "SELECT 'it\\'s;', \"a\\\", \"b;\";",
        '/*!50003 SET SQL_MODE=@OLD_SQL_MODE */;',
        "SELECT 'C:\\', 'x;';"
      )
    end

    it 'ignores the case of such a variable, and one that is only named like the setting' do
      expect_whole(
        :mysql,
        "SET @Old = @@sql_mode, sql_mode = 'NO_BACKSLASH_ESCAPES';", "SELECT 'C:\\', 'x;';", 'SET sql_mode = @OLD;',
        "SET @sql_mode = 'NO_BACKSLASH_ESCAPES';", "SELECT 'it\\'s;';", "SET @@sql_mode = 'NO_BACKSLASH_ESCAPES';", "SELECT 'C:\\', 'x;';"
      )
    end

    it 'starts in the sql_mode of the text before, and tells the one it ends in' do
      lexer = described_class.new("SELECT 'C:\\'; SELECT 'x'; SET sql_mode = 'ansi_quotes';", dialect: :mysql, sql_mode: "'NO_BACKSLASH_ESCAPES'")

      expect(Array.new(2) { lexer.statements.size }).to eq([3, 3])
      expect(lexer.sql_mode).to eq("'ANSI_QUOTES'")
    end

    it 'takes "..." for an identifier, without escapes, under ANSI_QUOTES' do
      expect_whole(:mysql, "SET sql_mode = 'ANSI_QUOTES';", "SELECT \"a\\\", 'b\\';';", 'SET sql_mode = DEFAULT;', 'SELECT "a\";";')
    end

    it 'keeps an object of MariaDB\'s Oracle mode whole: it ends where the dump restores the sql_mode' do
      set_mode = "SET @saved_sql_mode = @@sql_mode, sql_mode = 'PIPES_AS_CONCAT,ANSI_QUOTES,ORACLE';"
      restore_mode = 'SET sql_mode = @saved_sql_mode;'

      expect_whole(
        :mysql,
        set_mode,
        <<~SQL.strip,
          CREATE PROCEDURE p(a IN INT, b OUT VARCHAR2) AS
            x VARCHAR2(10) := 'a;b';
            CURSOR c IS SELECT id FROM logs;
          BEGIN
            FOR i IN 1..3 LOOP
              EXIT counting WHEN i = 2;
            END LOOP;
          EXCEPTION
            WHEN OTHERS THEN b := 'END;';
          END;
        SQL
        restore_mode,
        set_mode,
        "CREATE PACKAGE pkg AS\n  FUNCTION f1 RETURN INT;\n  PROCEDURE p1(a INT);\nEND;",
        restore_mode,
        'CREATE PROCEDURE q() BEGIN SELECT 1; SELECT 2; END;',
        set_mode,
        'CREATE FUNCTION f RETURN INT AS BEGIN SELECT 1; RETURN 2; END;'
      )
    end

    it 'keeps a package whole in any sql_mode' do
      expect_whole(
        :mysql,
        "SET @saved_sql_mode = @@sql_mode, sql_mode = 'STRICT_TRANS_TABLES';",
        'CREATE PACKAGE p FUNCTION f1() RETURNS INT; PROCEDURE p1(); END;',
        'SET sql_mode = @saved_sql_mode, collation_connection = @saved_collation_connection;',
        "SET @saved_sql_mode = @@sql_mode, sql_mode = 'STRICT_TRANS_TABLES';",
        'CREATE OR REPLACE PACKAGE BODY p FUNCTION f1() RETURNS INT BEGIN RETURN 1; END; END;',
        'SET sql_mode = @saved_sql_mode;'
      )
    end

    it 'supports MariaDB anonymous blocks and transactions' do
      expect_whole(:mysql, 'BEGIN NOT ATOMIC SELECT 1; SELECT 2; END;', 'BEGIN;', 'COMMIT;')
    end

    it 'obeys DELIMITER lines and ends the statements with ";"' do
      sql = <<~SQL
        SELECT 1;
        DELIMITER //
        CREATE PROCEDURE p()
        BEGIN
          SELECT '//', 1; -- it's // fine
        END //
        CREATE PROCEDURE q() SELECT 2;//
        delimiter ;
        SELECT 3;
      SQL

      expect(described_class.new(sql, dialect: :mysql).statements.map(&:to_h)).to eq(
        [
          { text: 'SELECT 1;', line: 1 },
          { text: "CREATE PROCEDURE p()\nBEGIN\n  SELECT '//', 1; -- it's // fine\nEND;", line: 3 },
          { text: 'CREATE PROCEDURE q() SELECT 2;', line: 7 },
          { text: 'SELECT 3;', line: 9 }
        ]
      )
    end

    it 'splits a mysqldump trigger' do
      sql = <<~SQL
        DELIMITER ;;
        /*!50003 CREATE*/ /*!50017 DEFINER=`root`@`%`*/ /*!50003 TRIGGER t BEFORE INSERT ON a FOR EACH ROW BEGIN SET @a = 1; END */;;
        DELIMITER ;
      SQL

      expect(split(sql, :mysql)).to eq(
        ['/*!50003 CREATE*/ /*!50017 DEFINER=`root`@`%`*/ /*!50003 TRIGGER t BEFORE INSERT ON a FOR EACH ROW BEGIN SET @a = 1; END */;']
      )
    end
  end

  describe 'SQLite' do
    it 'keeps trigger bodies whole' do
      expect_whole(
        :sqlite,
        <<~SQL.strip,
          CREATE TRIGGER t AFTER UPDATE OF begin, end ON shifts
          WHEN CASE NEW.a WHEN 1 THEN 1 ELSE 0 END
          BEGIN
            UPDATE a SET b = CASE WHEN NEW.end > 1 THEN 'END;' END;
            SELECT begin, end FROM shifts;
          END;
        SQL
        'CREATE TEMP TRIGGER u INSERT ON a BEGIN SELECT 1; END;'
      )
    end

    it 'knows [bracketed] and `backticked` identifiers' do
      expect_whole(:sqlite, "CREATE TABLE [a;'b] (`c;\"` int);")
    end
  end

  # 16 times the text takes 16 times as long, or 256 times with a quadratic step (rescanning, copying the
  # rest of the text). The fastest of three runs: on a shared machine one run can take several times longer
  it 'is linear in the size of the text' do
    seconds = [1, 16].map do |factor|
      table = "CREATE TABLE \"a\" (\n  \"name\" varchar DEFAULT 'it''s' NOT NULL\n);\n\n"
      function = "CREATE FUNCTION f() RETURNS int LANGUAGE sql\nBEGIN ATOMIC\n SELECT CASE WHEN 1 THEN 2 END;\nEND;\n\n"
      sql = (table * 9 * 200 * factor) + (function * 200 * factor)
      Array.new(3) do
        started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
        expect(described_class.new(sql).statements.size).to eq(2000 * factor)
        Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started
      end.min
    end

    expect(seconds.last).to be < seconds.first * 100
  end
end
