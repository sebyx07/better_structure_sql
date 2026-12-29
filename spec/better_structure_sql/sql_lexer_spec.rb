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

      it 'gives a comment without an end as a statement: the file may be cut off' do
        expect(split("SELECT 1;\n/* a; b\n", dialect)).to eq(['SELECT 1;', '/* a; b'])
      end

      it 'tells what the text ends inside of: the file may be cut off' do
        texts = ['SELECT 1; /* a', "SELECT 1; SELECT 'it''s;", 'SELECT 1 AS "a', "SELECT 1 /* a; 'b' */ + /* c", "SELECT 'a'; -- it's", 'SELECT 1;', '']
        lexers = texts.map { |sql| described_class.new(sql, dialect:).tap(&:statements) }

        expect(lexers.map(&:unclosed)).to eq(['/*', "'", '"', '/*', nil, nil, nil])
      end

      it 'skips a byte order mark' do
        lexer = described_class.new("\uFEFFSELECT 1;\n\uFEFF-- a file joined to it\nSELECT 2;", dialect:)

        expect(lexer.statements.map(&:to_h)).to eq([{ text: 'SELECT 1;', line: 1 }, { text: 'SELECT 2;', line: 3 }])
        expect(lexer.fragments.map(&:first)).to eq(["\uFEFF", "\n\uFEFF-- a file joined to it\n", ''])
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
        sql = %q(SET sql_mode = 'ANSI_QUOTES'; /* a */ CREATE TRIGGER t AFTER INSERT ON a FOR EACH ROW BEGIN SELECT "b;", 'c;'; END; SELECT 1)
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

    it 'reads an E string on after a line break, which still has backslash escapes there' do
      expect_whole(
        :postgresql,
        "SELECT E'a'\n'it\\'s;', 1;",
        "SELECT E'a' -- it's\r\n -- one string;\n \t'it\\'s;'\n'\\';', 1;",
        "SELECT 'a'\n'\\', 'x;';",
        "SELECT E'a\\\\' '\\', 'x;';"
      )
    end

    it 'ends a line comment at a carriage return, as the server does: the statement after it would be lost' do
      sql = "-- Tables\rCREATE TABLE a (id int -- it's\r);\r-- f\rCREATE -- b\rFUNCTION f() RETURNS int LANGUAGE sql BEGIN -- c;\r ATOMIC SELECT 1; END;\r"

      expect(split(sql, :postgresql)).to eq(
        ["CREATE TABLE a (id int -- it's\r);", "CREATE -- b\rFUNCTION f() RETURNS int LANGUAGE sql BEGIN -- c;\r ATOMIC SELECT 1; END;"]
      )
      expect(%i[mysql sqlite].map { |dialect| split("-- a\rSELECT 1;\nSELECT 2;", dialect) }).to eq([['SELECT 2;'], ['SELECT 2;']])
    end

    it 'skips the lines with which pg_dump protects psql, and no other command of psql' do
      sql = "--\n-- PostgreSQL database dump\n--\n\n\\restrict a;'b\n\nSELECT 1;\n\n\\unrestrict a;'b\n\n"

      expect(split(sql, :postgresql)).to eq(['SELECT 1;'])
      expect(split("\\restricted a\nSELECT 1;", :postgresql)).to eq(["\\restricted a\nSELECT 1;"])
      expect(split("\\restrict a\nSELECT 1;", :sqlite)).to eq(["\\restrict a\nSELECT 1;"])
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

  it 'does not find a keyword in a name with characters outside ASCII' do
    case_expression = 'CASE WHEN endémique = 1 THEN écase ELSE débegin END'

    expect_whole(:sqlite, "CREATE TRIGGER t AFTER INSERT ON a BEGIN SELECT #{case_expression}; SELECT 2; END;")
    expect_whole(:mysql, "CREATE TRIGGER t AFTER INSERT ON a FOR EACH ROW BEGIN SET @a = #{case_expression}; SET @b = 1; END;")
    expect_whole(:postgresql, "CREATE FUNCTION f() RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT #{case_expression} FROM a; SELECT 2; END;")
  end

  it 'tells where strings, quoted names, comments and dollar-quoted bodies stand' do
    quoted = ->(sql, dialect) { described_class.new(sql, dialect:).quoted.map { |range| sql.b[range].force_encoding('UTF-8') } }

    expect(quoted.call(%(SELECT 'é;', "b", 1 -- c\n, E'\\'' /* d */;\n/* e */ DO $x$ 'f' $x$;), :postgresql)).to eq(["'é;'", '"b"', '-- c', "'\\''", '/* d */', '/* e */', "$x$ 'f' $x$"])
    expect(quoted.call("CREATE PROCEDURE p() BEGIN SELECT 'a', `p` # b\n; END; SELECT 'cut", :mysql)).to eq(["'a'", '`p`', '# b', "'cut"])
    expect(quoted.call('SELECT [a], 1', :sqlite)).to eq(['[a]'])
  end

  it 'tells which quote of one dialect only is left open' do
    texts = { postgresql: ['SELECT $a$ $$ $b$', 'SELECT /* a /* b */ c'], mysql: ['SELECT `a', '/*!50003 SELECT 1', "/*!50003 SELECT '*/"], sqlite: ['SELECT [a', 'SELECT `a``'] }
    unclosed = texts.to_h { |dialect, sqls| [dialect, sqls.map { |sql| described_class.new(sql, dialect:).tap(&:statements).unclosed }] }

    expect(unclosed).to eq(postgresql: ['$a$', '/*'], mysql: ['`', '/*', '/*'], sqlite: ['[', '`'])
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
        'CREATE PROCEDURE q() BEGIN WHILE x DO SET x = 0; END /* of the loop */ WHILE; SELECT 1; END;',
        "CREATE # a;\nPROCEDURE q() BEGIN IF x THEN SELECT 1; END # it's\n IF; SELECT 1; END;"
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

    it 'takes REPEAT with a parenthesis for the block where a statement starts' do
      block = 'REPEAT (SELECT 1); SET a = 0; UNTIL a = 0 END REPEAT'

      expect_whole(
        :mysql,
        "CREATE PROCEDURE p(a int) #{block};",
        "CREATE PROCEDURE p(a int) l: #{block} l;",
        "CREATE PROCEDURE p(a int) BEGIN #{block}; l: #{block} l; SELECT 2; END;",
        "CREATE PROCEDURE `repeat`(a int)\n    READS SQL DATA\n    SQL SECURITY INVOKER\n    COMMENT 'SET ; it''s'\n-- why;\n#{block};",
        'CREATE PROCEDURE p() REPEAT/* ; */((SELECT 1) UNION (SELECT 2)); UNTIL 1 END REPEAT;',
        "CREATE PROCEDURE p(a int) IF a THEN #{block}; ELSE #{block}; END IF;",
        "CREATE PROCEDURE p(a int) CASE a WHEN 1 THEN #{block}; ELSE #{block}; END CASE;",
        "CREATE PROCEDURE p(a int) WHILE a DO #{block}; END WHILE;",
        "CREATE PROCEDURE p(a int) REPEAT #{block}; UNTIL 1 END REPEAT;",
        "CREATE PROCEDURE p(a int) BEGIN DECLARE EXIT HANDLER FOR SQLSTATE VALUE '23000', NOT FOUND, 1051 #{block}; SELECT 1; END;",
        "CREATE TRIGGER t BEFORE INSERT ON b FOR EACH ROW FOLLOWS `t 0` #{block};",
        "CREATE EVENT e ON SCHEDULE EVERY 1 DAY COMMENT 'DO' DO #{block};",
        "CREATE FUNCTION f(a int) RETURNS set('a','b') CHARACTER SET utf8mb4 DETERMINISTIC REPEAT (SELECT 1 INTO @a); RETURN 'a'; UNTIL 1 END REPEAT;"
      )
    end

    it 'takes it for the function elsewhere' do
      choice = "CASE WHEN a THEN REPEAT('a', 2) ELSE REPEAT('b', 2) END"
      [
        "SELECT REPEAT('a', 2), REPEAT ('b', 2)", "SET @a = REPEAT('a', 2)", "CALL q(REPEAT(REPEAT('a', 2), 2))", 'SET @a = REPEAT((SELECT 1), 2)',
        "DO REPEAT('a', 2)", "WHILE a DO DO REPEAT('a', 2); END WHILE", "SELECT #{choice}", "SET @a = #{choice}", "EXECUTE IMMEDIATE REPEAT(' SELECT 1', 1)",
        "UPDATE b SET c = 1 WHERE a AND REPEAT('a', 1) = 'a'", "CASE WHEN REPEAT('a', 1) = 'a' THEN SELECT REPEAT('a', 1); END CASE",
        "REPEAT SELECT 1; UNTIL REPEAT('a', 1) = 'a' END REPEAT"
      ].each do |body|
        expect_whole(:mysql, "CREATE PROCEDURE p(a int) #{body};", "CREATE PROCEDURE p(a int) BEGIN #{body}; SELECT 1; END;")
      end
      expect_whole(:mysql, "CREATE FUNCTION f(a int) RETURNS text RETURN #{choice};", "CREATE TRIGGER t BEFORE INSERT ON b FOR EACH ROW SET NEW.c = REPEAT('a', 3);")
    end

    it 'takes FOR ... IN for a loop only where a statement starts' do
      expect_whole(
        :mysql,
        "CREATE PROCEDURE p(a int) SELECT SUBSTRING('abc' FROM 1 FOR 2) IN ('a', 'b');",
        "CREATE PROCEDURE p(a int) BEGIN IF SUBSTRING('abc' FROM 1 FOR a) IN ('a', 'b') THEN SELECT 1; END IF; SELECT 2; END;",
        'CREATE PROCEDURE p() BEGIN IF NEXT VALUE FOR s IN (1, 2) THEN SELECT 1; END IF; SELECT 2; END;',
        'CREATE PROCEDURE p() FOR i /* ; */ IN 1..3 DO SELECT i; SELECT 2; END FOR;',
        'CREATE PROCEDURE p() BEGIN FOR `my i` IN REVERSE 1..3 DO SELECT 1; SELECT 2; END FOR; SELECT 3; END;',
        'CREATE PROCEDURE p() l: FOR r IN (SELECT 1 AS a) DO REPEAT (SELECT r.a); UNTIL 1 END REPEAT; END FOR l;'
      )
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
        'CREATE PROCEDURE p() BEGIN CASE WHEN x > CASE WHEN y THEN 1 END THEN SELECT start, end FROM shifts; END CASE; SELECT 1; END;',
        'CREATE PROCEDURE p() BEGIN SELECT CASE WHEN x THEN CASE y WHEN 1 THEN 2 END ELSE CASE WHEN z THEN 3 END END, end FROM shifts; SELECT 1; END;',
        'CREATE PROCEDURE p() SELECT begin FROM shifts;',
        'CREATE FUNCTION f(begin int) RETURNS int DETERMINISTIC RETURN begin + 1;',
        'CREATE FUNCTION f(begin int) RETURNS int DETERMINISTIC RETURN 1 + begin IS NULL;',
        'CREATE PROCEDURE p() SELECT begin - 1 FROM shifts;',
        'CREATE PROCEDURE p(a int DEFAULT (SELECT 1)) BEGIN SELECT a; END;',
        'CREATE FUNCTION f(begin int) RETURNS int BEGIN DECLARE EXIT HANDLER FOR NOT FOUND RETURN begin + 1; RETURN begin + 2; END;'
      )
    end

    it 'does not take them, or one named handler, for keywords where the body is a single statement or a CASE decides' do
      expect_whole(
        :mysql,
        'CREATE PROCEDURE begin(begin int) SET @x = begin + 1;',
        'CREATE PROCEDURE p() DELETE FROM shifts WHERE begin IS NULL ORDER BY begin DESC LIMIT 1;',
        'CREATE PROCEDURE p(a int) IF a THEN DELETE FROM shifts WHERE begin IS NULL; END IF;',
        'CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO DELETE FROM shifts WHERE begin BETWEEN 1 AND 2;',
        'CREATE TRIGGER t BEFORE INSERT ON begin FOR EACH ROW UPDATE shifts SET a = 1 WHERE begin AND a;',
        'CREATE PROCEDURE p() BEGIN DECLARE EXIT HANDLER FOR NOT FOUND DELETE FROM shifts WHERE begin IS NULL; SELECT 1; END;',
        'CREATE PROCEDURE p() BEGIN SELECT a FROM shifts ORDER BY end FOR UPDATE; SELECT 1; END;',
        'CREATE PROCEDURE p() BEGIN SELECT CASE WHEN end THEN end ELSE end END FROM shifts; SELECT 1; END;',
        'CREATE PROCEDURE p() BEGIN SELECT handler, begin FROM shifts; SELECT 1; END;',
        'CREATE PROCEDURE p(end int) CASE (SELECT CASE 1 WHEN 1 THEN end WHEN 3 THEN 2 END) WHEN 1 THEN BEGIN SELECT 1; END; END CASE;',
        'CREATE PROCEDURE p(a int) CASE CASE a WHEN 1 THEN (SELECT 1 AS end LIMIT 1) WHEN (SELECT 2 end) THEN 3 END WHEN 1 THEN BEGIN SELECT 1; END; END CASE;',
        'CREATE PROCEDURE p(end int) CASE CASE 1 WHEN end - end THEN 1 + end WHEN 3 THEN 2 ELSE end END WHEN 1 THEN BEGIN SELECT 1; END; END CASE;',
        "CREATE PROCEDURE p(a int) CASE CASE a WHEN 1 THEN 2 /* > */ END WHEN 1 THEN BEGIN SELECT 1; -- >\nEND; END CASE;"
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
        "SET @sql_mode = 'NO_BACKSLASH_ESCAPES';", "SELECT 'it\\'s;';", "SET @@SESSION.sql_mode := 'NO_BACKSLASH_ESCAPES';", "SELECT 'C:\\', 'x;';"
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

    it 'keeps the dollar-quoted body of a JavaScript routine whole, and takes $ for a part of a name elsewhere' do
      expect_whole(
        :mysql,
        "CREATE FUNCTION `f`(a int) RETURNS int\n    LANGUAGE JAVASCRIPT\nAS $$return a; it's; BEGIN$$;",
        <<~SQL.strip,
          CREATE DEFINER=`root`@`%` PROCEDURE `p`(a int)
              NO SQL
              LANGUAGE JAVASCRIPT
              COMMENT 'x;''y'
          AS $JAVASCRIPT$ let s = "it's; $$ `x"; // end
           return s.length; $JAVASCRIPT$;
        SQL
        'CREATE LIBRARY IF NOT EXISTS l LANGUAGE JAVASCRIPT AS /* c */ $js$ export function f() { return 1; } $js$;',
        'CREATE PROCEDURE q() SELECT 1 AS $$;', 'CREATE PROCEDURE r() BEGIN SELECT a$$b AS $$ FROM $$; SELECT 2; END;', 'SELECT 1 AS $$;', 'SELECT a$$b, 2;'
      )
      expect(described_class.new('CREATE FUNCTION f() RETURNS int LANGUAGE JAVASCRIPT AS $$ return 1; ', dialect: :mysql).tap(&:statements).unclosed).to eq('$$')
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

    it 'does not take a table named begin for the start of the body' do
      expect_whole(
        :sqlite,
        'CREATE TRIGGER t AFTER INSERT ON begin BEGIN SELECT 1; SELECT 2; END;',
        'CREATE TRIGGER t AFTER UPDATE OF begin, end ON begin BEGIN SELECT begin, end FROM begin; SELECT 2; END;'
      )
    end

    it 'knows [bracketed] and `backticked` identifiers' do
      expect_whole(:sqlite, "CREATE TABLE [a;'b] (`c;\"` int);")
    end
  end

  # 16 times the text takes 16 times as long, or 256 times with a quadratic step (rescanning, copying the
  # rest of the text). The fastest of three runs: on a shared machine one run can take several times longer
  def expect_linear(dialect)
    seconds = [1, 16].map do |factor|
      sql, count = yield factor
      Array.new(3) do
        started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
        expect(described_class.new(sql, dialect:).statements.size).to eq(count)
        Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started
      end.min
    end

    expect(seconds.last).to be < seconds.first * 100
  end

  it 'is linear in the size of the text' do
    table = "CREATE TABLE \"a\" (\n  \"name\" varchar DEFAULT 'it''s' NOT NULL\n);\n\n"
    function = "CREATE FUNCTION f() RETURNS int LANGUAGE sql\nBEGIN ATOMIC\n SELECT CASE WHEN 1 THEN 2 END;\nEND;\n\n"

    expect_linear(:postgresql) { |factor| [(table * 9 * 200 * factor) + (function * 200 * factor), 2000 * factor] }
  end

  it 'is linear in Oracle mode, also when no later statement restores the sql_mode' do
    expect_linear(:mysql) { |factor| ["SET sql_mode = 'ORACLE';\n#{"CREATE VIEW v AS SELECT 'a view' AS a;\n" * 400 * factor}", (400 * factor) + 1] }
  end
end
