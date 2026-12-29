# frozen_string_literal: true

require 'spec_helper'
require 'better_structure_sql/adapters/mysql_adapter'

# The statements are what MySQL 8.4 and MariaDB 11.8 print for the fixtures in spec/fixtures/mysql_round_trip
RSpec.describe BetterStructureSql::Adapters::MysqlAdapter do
  let(:connection) { double('ActiveRecord::Connection') }
  let(:adapter)    { described_class.new(connection) }
  let(:version)    { '8.4.3' }
  let(:tables)     { adapter.fetch_tables(connection) }
  let(:indexes)    { adapter.fetch_indexes(connection) }

  before do
    allow(connection).to receive(:execute)
    allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return(version)
    stub_client_character_set('utf8mb4')
  end

  def stub_client_character_set(name)
    allow(connection).to receive(:select_value).with('SELECT @@SESSION.character_set_client').and_return(name)
  end

  def stub_rows(pattern, rows)
    allow(connection).to receive(:select_rows).with(pattern).and_return(rows)
  end

  # @param definitions [Hash<String, String>] Table name => output of SHOW CREATE TABLE
  def stub_tables(definitions, collation: 'utf8mb4_0900_ai_ci', type: 'BASE TABLE')
    stub_rows(/FROM information_schema.TABLES/, definitions.keys.map { |name| [name, 'app', 'InnoDB', collation, type] })
    definitions.each { |name, sql| stub_rows("SHOW CREATE TABLE `#{name}`", [[name, sql]]) }
  end

  def stub_table(items, options = 'ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci', **)
    stub_tables({ 't' => "CREATE TABLE `t` (\n  #{items.join(",\n  ")}\n) #{options}" }, **)
  end

  def columns(*keys)
    tables.first[:columns].map { |column| column.values_at(:name, *keys) }
  end

  describe '#fetch_tables' do
    it 'returns every part of a column' do
      stub_table(['`total` decimal(10,2) unsigned GENERATED ALWAYS AS ((`price` * 2)) STORED NOT NULL COMMENT \'sum\''])

      expect(tables.first[:columns]).to eq(
        [
          { name: 'total', type: 'decimal(10,2) unsigned', nullable: false, default: nil, auto_increment: false, on_update: nil,
            generated: { expression: '(`price` * 2)', kind: 'STORED' }, charset: nil, collation: nil, attributes: "COMMENT 'sum'" }
        ]
      )
    end

    it 'takes defaults as the server prints them, numbers without quotes and NULL as no default' do
      stub_table([
        "`price` decimal(10,2) DEFAULT '1.50'", "`flag` tinyint(1) DEFAULT '1'", "`born` year DEFAULT '2020'", "`bits` bit(3) DEFAULT b'101'",
        '`bytes` varbinary(10) DEFAULT 0x00FF10', "`word` varchar(9) DEFAULT 'NULL'", "`text` varchar(20) DEFAULT 'it''s, (a \\\\ b\\n'",
        '`none` int DEFAULT NULL', '`token` varchar(36) DEFAULT (concat(_utf8mb4\'a\\\'b\',uuid()))',
        '`at` datetime(3) DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3)'
      ])

      expect(columns(:default, :on_update)).to eq(
        [
          ['price', '1.50', nil], ['flag', '1', nil], ['born', '2020', nil], ['bits', "b'101'", nil], ['bytes', '0x00FF10', nil],
          ['word', "'NULL'", nil], ['text', "'it''s, (a \\\\ b\\n'", nil], ['none', nil, nil],
          ['token', "(concat(_utf8mb4'a\\'b',uuid()))", nil], ['at', 'CURRENT_TIMESTAMP(3)', 'CURRENT_TIMESTAMP(3)']
        ]
      )
    end

    it 'keeps clauses it does not take apart, without the version comments around them' do
      stub_table([
        "`id` int NOT NULL AUTO_INCREMENT /*!80023 INVISIBLE */ COMMENT 'keeps /*!80023 this */, and that'",
        '`place` point /*!80003 SRID 4326 */ DEFAULT NULL', '`loose` int NOT SECONDARY DEFAULT NULL', '`seen_at` timestamp NULL DEFAULT NULL'
      ])

      expect(columns(:type, :auto_increment, :attributes)).to eq(
        [
          ['id', 'int', true, "INVISIBLE COMMENT 'keeps /*!80023 this */, and that'"], ['place', 'point', false, 'SRID 4326'],
          ['loose', 'int', false, 'NOT SECONDARY'], ['seen_at', 'timestamp', false, 'NULL']
        ]
      )
    end

    # Created as printed, the column would be NOT NULL, and number the rows that come without a value
    it 'writes the NULL of an AUTO_INCREMENT column, which the server leaves out' do
      stub_table(['`a` int AUTO_INCREMENT', "`b` int AUTO_INCREMENT /*!80023 INVISIBLE */ COMMENT 'c'", '`c` int NOT NULL AUTO_INCREMENT', '`d` int DEFAULT NULL'])

      expect(columns(:attributes)).to eq([%w[a NULL], ['b', "NULL INVISIBLE COMMENT 'c'"], ['c', nil], ['d', nil]])
    end

    it 'looks up the collation when only the character set is printed' do
      stub_table(['`a` varchar(5) CHARACTER SET latin1 DEFAULT NULL', '`b` varchar(5) CHARACTER SET latin1 COLLATE latin1_bin DEFAULT NULL', '`c` varchar(5) DEFAULT NULL'])
      stub_rows(/FROM information_schema.CHARACTER_SETS/, [%w[latin1 latin1_swedish_ci], %w[utf8mb4 utf8mb4_0900_ai_ci]])

      expect(columns(:collation)).to eq([%w[a latin1_swedish_ci], %w[b latin1_bin], ['c', nil]])
    end

    it 'returns the primary key with prefix lengths, directions and options' do
      stub_table(['`a``b` varchar(300) NOT NULL', '`c,d` int NOT NULL', "PRIMARY KEY (`a``b`(10),`c,d` DESC) USING BTREE COMMENT 'pk'"])

      expect(tables.first).to include(primary_key: ['a`b', 'c,d'], primary_key_definition: "PRIMARY KEY (`a``b`(10), `c,d` DESC) USING BTREE COMMENT 'pk'")
    end

    it 'returns CHECK constraints in name order, then keys and foreign keys in theirs' do
      stub_table([
        '`a` int DEFAULT NULL', 'CONSTRAINT `b` CHECK ((`a` <> _utf8mb4\'x\\\'y, (\')) /*!80016 NOT ENFORCED */',
        'KEY `z` (`a`)', "FULLTEXT KEY `f` (`b`) COMMENT 'it''s'", 'CONSTRAINT `fk` FOREIGN KEY (`a`) REFERENCES `other` (`id`)',
        'CONSTRAINT `FK_2` FOREIGN KEY (`a`,`b`) REFERENCES `t` (`c`, `d`) ON DELETE CASCADE', 'CONSTRAINT `a``c` CHECK ((`a` > 1))'
      ])

      expect(tables.first).to include(
        constraints: [
          { name: 'a`c', definition: 'CHECK ((`a` > 1))', type: :check },
          { name: 'b', definition: "CHECK ((`a` <> _utf8mb4'x\\'y, (')) NOT ENFORCED", type: :check }
        ],
        other_items: [
          "FULLTEXT KEY `f` (`b`) COMMENT 'it''s'", 'KEY `z` (`a`)', 'CONSTRAINT `FK_2` FOREIGN KEY (`a`, `b`) REFERENCES `t` (`c`, `d`) ON DELETE CASCADE',
          'CONSTRAINT `fk` FOREIGN KEY (`a`) REFERENCES `other` (`id`)'
        ]
      )
    end

    ['8.4.3', '11.8.2-MariaDB'].each do |version|
      context "with #{version}" do
        let(:version) { version }

        it 'sorts tables, checks, keys and foreign keys by the bytes of their names, whatever the server does' do
          names = %w[Zoe _x a_b ab zed é]
          shuffled = %w[é zed ab _x Zoe a_b]
          items = shuffled.flat_map { |name| ["KEY `#{name}` (`a`)", "CONSTRAINT `f#{name}` FOREIGN KEY (`a`) REFERENCES `é` (`a`)", "CONSTRAINT `c#{name}` CHECK (`a` > 1)"] }
          stub_tables(shuffled.index_with { |name| "CREATE TABLE `#{name}` (\n  #{['`a` int DEFAULT NULL', *items].join(",\n  ")}\n) ENGINE=InnoDB" })

          expect(tables.pluck(:name)).to eq(names)
          expect(tables.first[:constraints].pluck(:name)).to eq(names.map { |name| "c#{name}" })
          expect(tables.first[:other_items].map { |item| item[/`(.*?)`/, 1] }).to eq(names + names.map { |name| "f#{name}" })
        end
      end
    end

    it 'keeps table options, except the counter and what information_schema.TABLES says' do
      stub_table(['`a` int DEFAULT NULL'],
                 "/*!50100 TABLESPACE `fast disk` */ ENGINE=InnoDB AUTO_INCREMENT=100 DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci /*!80023 AUTOEXTEND_SIZE=4194304 */ ROW_FORMAT=COMPRESSED COMMENT='ENGINE=x\\nPARTITION BY y'")

      expect(tables.first).to include(
        engine: 'InnoDB', collation: 'utf8mb4_0900_ai_ci', partitioning: nil,
        options: "TABLESPACE `fast disk` AUTOEXTEND_SIZE=4194304 ROW_FORMAT=COMPRESSED COMMENT='ENGINE=x\\nPARTITION BY y'"
      )
    end

    it 'leaves out tables of another server, whose options can hold its password' do
      stub_rows(/FROM information_schema.TABLES/, %w[FEDERATED CONNECT SPIDER SPHINX].map { |engine| [engine.downcase, 'app', engine, 'utf8mb4_bin', 'BASE TABLE'] })

      expect(tables).to eq([])
    end

    it 'leaves out the CONNECTION a table keeps from its former engine' do
      stub_table(['`a` int DEFAULT NULL'],
                 "ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='CONNECTION=''x''' CONNECTION='mysql://user:se''cret@host:3306/db/t' ROW_FORMAT=DYNAMIC")

      expect(tables.first[:options]).to eq("COMMENT='CONNECTION=''x''' ROW_FORMAT=DYNAMIC")
    end

    it 'sorts by bytes, whatever lower_case_table_names makes of the catalog' do
      stub_tables(%w[a_b Aa ab B].index_with { |name| "CREATE TABLE `#{name}` (\n  `id` int DEFAULT NULL\n) ENGINE=InnoDB" })

      expect(tables.pluck(:name)).to eq(%w[Aa B a_b ab])
    end

    it 'returns text in UTF-8, although the server sends it without a character set' do
      stub_table(["`a` varchar(9) GENERATED ALWAYS AS (concat(_utf8mb4'😀',`id`)) STORED COMMENT 'é'".b])

      expect(columns(:generated, :attributes)).to eq([['a', { expression: "concat(_utf8mb4'😀',`id`)", kind: 'STORED' }, "COMMENT 'é'"]])
    end

    it 'names the time zone a TIMESTAMP default was read in' do
      stub_table(["`at` timestamp NOT NULL DEFAULT '2020-01-01 12:00:00'", 'KEY `i` (`at`)'])

      expect(tables.first[:settings]).to eq(time_zone: '+00:00')
    end

    it 'names no time zone for a default that has none' do
      stub_table([
        "`a` datetime DEFAULT '2020-01-01 12:00:00'", '`b` timestamp NULL DEFAULT CURRENT_TIMESTAMP', '`c` timestamp NULL DEFAULT NULL',
        "`d` timestamp NULL DEFAULT (TIMESTAMP'2020-01-01 00:00:00')", '`e` timestamp NULL'
      ])

      expect(tables.first[:settings]).to eq({})
    end

    it 'returns the partitioning clause' do
      stub_table(['`id` int NOT NULL'], <<~SQL.chomp)
        ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci
        /*!50100 PARTITION BY KEY */ /*!50611 ALGORITHM = 1 */ /*!50100 (id)
        (PARTITION a COMMENT = 'it\\'s */' ENGINE = InnoDB,
         PARTITION b ENGINE = InnoDB) */
      SQL

      expect(tables.first).to include(options: nil, partitioning: <<~SQL.chomp)
        PARTITION BY KEY ALGORITHM = 1 (id)
        (PARTITION a COMMENT = 'it\\'s */' ENGINE = InnoDB,
         PARTITION b ENGINE = InnoDB)
      SQL
    end

    it 'asks for a session without NO_ZERO_DATE when a default is a zero date' do
      stub_table(["`at` datetime NOT NULL DEFAULT '0000-00-00 00:00:00'", 'KEY `i` (`at`)'])

      expect(tables.first).to include(settings: { sql_mode: '' }, other_items: ['KEY `i` (`at`)'])
    end

    it 'asks for a session that is not strict when an ENUM or SET lists a value twice' do
      stub_rows(/FROM information_schema.CHARACTER_SETS/, [%w[latin1 latin1_swedish_ci]])
      settings = lambda do |type|
        stub_table(["`a` #{type}"])
        described_class.new(connection).fetch_tables(connection).first[:settings]
      end

      ["set('it''s','x','it''s') CHARACTER SET latin1", "enum('a','a') CHARACTER SET utf8mb4 COLLATE utf8mb4_bin"].each do |type|
        expect(settings.call(type)).to eq(sql_mode: '')
      end
      [
        "enum('a','b')", "enum('a','A') CHARACTER SET utf8mb4 COLLATE utf8mb4_bin", "enum('a','A') CHARACTER SET binary COLLATE binary",
        "set('e','é') CHARACTER SET utf8mb4 COLLATE utf8mb4_bin", "varchar(9) DEFAULT 'a,a'"
      ].each do |type|
        expect(settings.call(type)).to eq({})
      end
    end

    # The list of each collation is one a dump must ask about, or need not
    it 'asks about plain ASCII in every collation but those known to make nothing equal except upper and lower case' do
      asked = lambda do |type, collation|
        stub_table(["`a` #{type} CHARACTER SET #{collation[/\A[^_]+/]} COLLATE #{collation}"])
        queries = []
        allow(connection).to receive(:select_values) { |sql| queries << sql and [] }
        described_class.new(connection).fetch_tables(connection)
        queries.any?
      end

      %w[
        utf8mb4_0900_ai_ci utf8mb4_general_ci utf8mb4_unicode_ci utf8mb4_unicode_520_ci utf8mb4_uca1400_ai_ci utf8mb3_general_ci utf8_unicode_ci latin1_swedish_ci
        utf8mb4_bin latin1_bin
      ].each { |collation| expect([collation, asked.call("enum('c','ch','i','y')", collation)]).to eq([collation, false]) }
      %w[
        utf8mb4_lithuanian_ci utf8mb4_lt_0900_ai_ci utf8mb4_hu_0900_ai_ci utf8mb4_uca1400_lithuanian_ai_ci macce_general_ci swe7_swedish_ci utf8mb4_0900_as_cs
      ].each { |collation| expect([collation, asked.call("enum('c','ch')", collation)]).to eq([collation, true]) }
      expect(asked.call("set('x','x\\0')", 'utf8mb4_0900_ai_ci')).to be(true)
    end

    it 'lets the server tell which values are equal in a collation, in one query for all lists that can have such values' do
      stub_rows(/FROM information_schema.CHARACTER_SETS/, [%w[latin1 latin1_swedish_ci]])
      stub_tables({
                    'a' => "CREATE TABLE `a` (\n  `x` enum('it''s','b')\n) ENGINE=InnoDB",
                    'b' => "CREATE TABLE `b` (\n  `x` enum('y','n','Y') CHARACTER SET latin1,\n  `y` int\n) ENGINE=InnoDB",
                    'c' => "CREATE TABLE `c` (\n  `x` set('ss','ß') CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci\n) ENGINE=InnoDB",
                    'd' => "CREATE TABLE `d` (\n  `x` enum('à','é')\n) ENGINE=InnoDB",
                    'e' => "CREATE TABLE `e` (\n  `x` enum('i','y') CHARACTER SET utf8mb4 COLLATE utf8mb4_lithuanian_ci\n) ENGINE=InnoDB"
                  })
      allow(connection).to receive(:select_values).with(<<~SQL.squish).and_return([0, 1, 3])
        SELECT 0 FROM (SELECT 'y' AS value UNION ALL SELECT 'n' UNION ALL SELECT 'Y') list
        HAVING COUNT(*) > COUNT(DISTINCT CONVERT(value USING latin1) COLLATE latin1_swedish_ci)
        UNION ALL SELECT 1 FROM (SELECT 'ss' AS value UNION ALL SELECT 'ß') list
        HAVING COUNT(*) > COUNT(DISTINCT CONVERT(value USING utf8mb4) COLLATE utf8mb4_unicode_ci)
        UNION ALL SELECT 2 FROM (SELECT 'à' AS value UNION ALL SELECT 'é') list
        HAVING COUNT(*) > COUNT(DISTINCT CONVERT(value USING utf8mb4) COLLATE utf8mb4_0900_ai_ci)
        UNION ALL SELECT 3 FROM (SELECT 'i' AS value UNION ALL SELECT 'y') list
        HAVING COUNT(*) > COUNT(DISTINCT CONVERT(value USING utf8mb4) COLLATE utf8mb4_lithuanian_ci)
      SQL

      expect(tables.pluck(:settings)).to eq([{}, { sql_mode: '' }, { sql_mode: '' }, {}, { sql_mode: '' }])
      expect(connection).to have_received(:select_values).once
    end

    it 'asks for both settings when a table has a zero date and another TIMESTAMP default' do
      stub_table(["`a` timestamp NOT NULL DEFAULT '0000-00-00 00:00:00'", "`b` timestamp NOT NULL DEFAULT '2020-01-01 12:00:00'"])

      expect(tables.first[:settings]).to eq(time_zone: '+00:00', sql_mode: '')
    end

    it 'raises on a statement it cannot read' do
      stub_rows(/FROM information_schema.TABLES/, [['t', 'app', 'InnoDB', 'utf8mb4_bin', 'BASE TABLE']])
      stub_rows('SHOW CREATE TABLE `t`', [['t', 'CREATE TABLE "t" ("id" int)']])

      expect { tables }.to raise_error(BetterStructureSql::Error, /Unable to parse table definition/)
    end

    it 'writes a binary default printed as raw bytes (MariaDB 10) in hex' do
      stub_table(["`it's` varbinary(10) DEFAULT '\\0\xFF\\n'' \\\\'", "`name` varchar(9) DEFAULT 'é, è'"])

      expect(columns(:default)).to eq([["it's", "x'00ff0a27205c'"], ['name', "'é, è'"]])
    end

    context 'with MariaDB' do
      let(:version) { '11.8.2-MariaDB-ubu2404' }

      it 'dumps LONGTEXT with the CHECK of the JSON type as JSON, and no other column' do
        stub_table([
          "`a` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL COMMENT 'x' CHECK (json_valid(`a`))",
          '`b` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin DEFAULT NULL CHECK (json_valid(`b`) and `id` > 1)',
          '`c` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci DEFAULT NULL CHECK (json_valid(`c`))'
        ])

        expect(columns(:type, :collation, :attributes)).to eq(
          [
            ['a', 'json', nil, "COMMENT 'x'"], ['b', 'longtext', 'utf8mb4_bin', 'CHECK (json_valid(`b`) and `id` > 1)'],
            ['c', 'longtext', 'utf8mb4_general_ci', 'CHECK (json_valid(`c`))']
          ]
        )
      end

      it 'does not tie the sequence of a default to the dumped database' do
        stub_table([
          '`a` int(11) DEFAULT nextval(`app`.`ids`)', '`b` int(11) DEFAULT (nextval(`other`.`ids`) + 1)', "`c` text DEFAULT 'nextval(`app`.`ids`)'",
          '`d` int(11) DEFAULT setval(`app`.`ids`,5,1)'
        ])

        expect(columns(:default)).to eq([%w[a nextval(`ids`)], ['b', '(nextval(`other`.`ids`) + 1)'], ['c', "'nextval(`app`.`ids`)'"], ['d', 'setval(`ids`,5,1)']])
      end

      it 'names the time zone the start of the history partitions was read in' do
        stub_table(['`a` int(11) DEFAULT NULL'], <<~SQL.chomp, type: 'SYSTEM VERSIONED')
          ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci WITH SYSTEM VERSIONING
           PARTITION BY SYSTEM_TIME INTERVAL 1 DAY STARTS TIMESTAMP'2024-01-01 00:00:00'
          PARTITIONS 3
        SQL

        expect(tables.first[:settings]).to eq(time_zone: '+00:00')
      end

      it 'drops the plain comments of the server, not text that looks like one' do
        stub_table([
          '`a` timestamp /* mariadb-5.3 */ NOT NULL DEFAULT current_timestamp()', "`b` int(11) DEFAULT NULL COMMENT '/* x */'",
          "CONSTRAINT `c` CHECK (`a` > TIMESTAMP/*WITH LOCAL TIME ZONE*/'2019-01-01 00:00:00')"
        ],
                   "ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COMMENT='/* x */' /* `PAGE_COMPRESSED`='*/' `ENCRYPTED`=NO */ ROW_FORMAT=FIXED")

        expect(columns(:type, :nullable, :attributes)).to eq([['a', 'timestamp', false, nil], ['b', 'int(11)', true, "COMMENT '/* x */'"]])
        expect(tables.first).to include(options: "COMMENT='/* x */' ROW_FORMAT=FIXED",
                                        constraints: [{ name: 'c', definition: "CHECK (`a` > TIMESTAMP'2019-01-01 00:00:00')", type: :check }])
      end

      it 'reads the spatial reference system, which SHOW CREATE TABLE leaves out' do
        stub_table(['`a` point NOT NULL', '`b` point DEFAULT NULL'])
        stub_rows(/FROM information_schema.GEOMETRY_COLUMNS/, [['t', 'a', 4326]])

        expect(columns(:type)).to eq([['a', 'point REF_SYSTEM_ID=4326'], %w[b point]])
      end

      it 'reads a time in an expression in the time zone of the session, and a TIMESTAMP default in the one of the dump' do
        read_in = lambda do |default, time|
          "CREATE TABLE `t` (\n  `at` timestamp NOT NULL DEFAULT '#{default}' CHECK (`at` > TIMESTAMP/*WITH LOCAL TIME ZONE*/'#{time}')\n) ENGINE=InnoDB"
        end
        stub_tables({ 't' => read_in.call('2020-01-01 00:00:00', '2019-01-01 00:00:00') })
        allow(connection).to receive(:execute).with(/SESSION time_zone = '\+00:00'/) do
          stub_rows('SHOW CREATE TABLE `t`', [['t', read_in.call('2020-01-01 05:00:00', '2019-01-01 05:00:00')]])
        end

        expect(columns(:default, :attributes)).to eq([['at', "'2020-01-01 05:00:00'", "CHECK (`at` > TIMESTAMP'2019-01-01 00:00:00')"]])
        expect(tables.first[:settings]).to eq(time_zone: '+00:00')
        expect(connection).to have_received(:execute).with('SET SESSION time_zone = @dump_time_zone')
      end

      it 'asks for a session that is not strict when a foreign key would cascade a NULL to a NOT NULL column' do
        parent = "CREATE TABLE `p` (\n  `id` int(11) NOT NULL,\n  `k` int(11) DEFAULT NULL,\n  `n` int(11) NOT NULL,\n  KEY `k` (`k`)\n) ENGINE=InnoDB"
        settings = lambda do |column, reference|
          stub_tables({ 'c' => "CREATE TABLE `c` (\n  `a` #{column},\n  CONSTRAINT `f` FOREIGN KEY (`a`) REFERENCES #{reference}\n) ENGINE=InnoDB", 'p' => parent })
          described_class.new(connection).fetch_tables(connection).first[:settings]
        end

        expect(settings.call('int(11) NOT NULL', '`p` (`k`) ON UPDATE CASCADE')).to eq(sql_mode: '')
        expect(settings.call('int(11) DEFAULT NULL', '`p` (`k`) ON UPDATE CASCADE')).to eq({})
        expect(settings.call('int(11) NOT NULL', '`p` (`n`) ON UPDATE CASCADE')).to eq({})
        expect(settings.call('int(11) NOT NULL', '`p` (`k`) ON DELETE CASCADE')).to eq({})
        expect(settings.call('int(11) NOT NULL', '`gone` (`k`) ON UPDATE CASCADE')).to eq({})
      end

      it 'reads a table without such a default once' do
        stub_table(["`at` timestamp NULL DEFAULT NULL CHECK (`at` > TIMESTAMP/*WITH LOCAL TIME ZONE*/'2019-01-01 00:00:00')"])

        expect(tables.first[:settings]).to eq({})
        expect(connection).not_to have_received(:execute).with(/time_zone/)
      end

      it 'keeps periods, before the keys' do
        stub_table([
          '`a` int(11) DEFAULT NULL', '`b` varchar(100) /*M!100301 COMPRESSED*/ DEFAULT NULL WITHOUT SYSTEM VERSIONING', 'PERIOD FOR SYSTEM_TIME (`s`, `e`)',
          'KEY `z` (`b`(3)) IGNORED', 'UNIQUE KEY `u` (`a`,`p` WITHOUT OVERLAPS)'
        ],
                   'ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci WITH SYSTEM VERSIONING', type: 'SYSTEM VERSIONED')

        expect(columns(:type, :attributes).last).to eq(['b', 'varchar(100) /*M!100301 COMPRESSED*/', 'WITHOUT SYSTEM VERSIONING'])
        expect(tables.first).to include(
          options: 'WITH SYSTEM VERSIONING',
          other_items: ['PERIOD FOR SYSTEM_TIME (`s`, `e`)', 'UNIQUE KEY `u` (`a`, `p` WITHOUT OVERLAPS)', 'KEY `z` (`b`(3)) IGNORED']
        )
      end

      it 'accepts zero dates, which the server does too' do
        stub_table(["`at` datetime NOT NULL DEFAULT '0000-00-00 00:00:00'"])

        expect(tables.first[:settings]).to eq({})
      end
    end
  end

  describe '#fetch_indexes' do
    it 'builds complete statements in name order, with every option' do
      stub_table([
        '`a` int DEFAULT NULL', 'UNIQUE KEY `uq` (`a`(10),`b` DESC)', 'KEY `idx_b` (`a`) USING BTREE KEY_BLOCK_SIZE=1024', "KEY `idxa` (`a`) COMMENT 'it''s' /*!80000 INVISIBLE */",
        'KEY `fn` ((lower(`note`)),`a`)', 'SPATIAL KEY `sp` (`place`)', 'FULLTEXT KEY `ft` (`bio`) /*!50100 WITH PARSER `ngram` */ '
      ])

      expect(indexes.pluck(:definition)).to eq(
        [
          'CREATE INDEX `fn` ON `t` ((lower(`note`)), `a`)',
          'CREATE FULLTEXT INDEX `ft` ON `t` (`bio`) WITH PARSER `ngram`',
          'CREATE INDEX `idx_b` ON `t` (`a`) USING BTREE KEY_BLOCK_SIZE=1024',
          "CREATE INDEX `idxa` ON `t` (`a`) COMMENT 'it''s' INVISIBLE",
          'CREATE SPATIAL INDEX `sp` ON `t` (`place`)',
          'CREATE UNIQUE INDEX `uq` ON `t` (`a`(10), `b` DESC)'
        ]
      )
      expect(indexes.last).to include(table: 't', name: 'uq', columns: %w[a b], unique: true)
      expect(indexes.first).to include(columns: ['a'], unique: false)
    end

    it 'starts with the unique key that takes the place of a missing primary key: the server uses the first one' do
      keys = ['UNIQUE KEY `z` (`a`)', 'UNIQUE KEY `y` (`b`)', 'KEY `x` (`n`)']
      names = lambda do |*items|
        stub_table(items)
        described_class.new(connection).fetch_indexes(connection).pluck(:name)
      end

      expect(names.call('`a` int NOT NULL', '`b` int NOT NULL', '`n` int DEFAULT NULL', *keys)).to eq(%w[z x y])
      expect(names.call('`a` int NOT NULL', '`b` int NOT NULL', 'PRIMARY KEY (`b`)', *keys)).to eq(%w[x y z])
      expect(names.call('`a` int DEFAULT NULL', '`b` int DEFAULT NULL', *keys)).to eq(%w[x y z])
      expect(names.call('`a` text NOT NULL', '`b` int DEFAULT NULL', 'UNIQUE KEY `z` (`a`(5))', *keys.drop(1))).to eq(%w[x y z])
      expect(names.call('`a` int NOT NULL', 'UNIQUE KEY `z` ((abs(`a`)))', 'KEY `x` (`a`)')).to eq(%w[x z])
      expect(names.call('`a` int GENERATED ALWAYS AS (1) VIRTUAL NOT NULL', '`b` int NOT NULL', *keys)).to eq(%w[x y z])
      expect(names.call('`a` int GENERATED ALWAYS AS (1) STORED NOT NULL', '`b` int NOT NULL', *keys)).to eq(%w[z x y])
    end

    context 'with MariaDB' do
      let(:version) { '11.8.2-MariaDB' }

      it 'knows that the columns of a period allow no NULL, when a unique key with one takes the place of a primary key' do
        stub_table([
          '`id` int(11) NOT NULL', '`a` date NOT NULL', '`z` date NOT NULL', '`other` int(11) NOT NULL', 'PERIOD FOR `per` (`a`, `z`)',
          'UNIQUE KEY `z` (`id`,`per` WITHOUT OVERLAPS)', 'UNIQUE KEY `b` (`other`)'
        ])

        expect(indexes.pluck(:name)).to eq(%w[z b])
      end

      it 'supports vector indexes' do
        stub_table(['`v` vector(4) NOT NULL', 'VECTOR KEY `idx_v` (`v`) `M`=\'8\' `DISTANCE`=\'cosine\'', 'KEY `idxa` (`a`) IGNORED'])

        expect(indexes.pluck(:definition)).to eq(
          ["CREATE VECTOR INDEX `idx_v` ON `t` (`v`) `M`='8' `DISTANCE`='cosine'", 'CREATE INDEX `idxa` ON `t` (`a`) IGNORED']
        )
      end
    end
  end

  describe '#fetch_foreign_keys' do
    let(:foreign_keys) { adapter.fetch_foreign_keys(connection) }

    before do
      allow(connection).to receive(:quote) { |value| "'#{value}'" }
      stub_rows(/FROM information_schema.STATISTICS WHERE TABLE_SCHEMA IN \('other_app'\)/, [['other_app', 'accounts', 'PRIMARY', 0, 'id']])
      stub_tables({
                    'accounts' => "CREATE TABLE `accounts` (\n  `region` int NOT NULL,\n  `code` int NOT NULL,\n  PRIMARY KEY (`region`,`code`)\n) ENGINE=InnoDB",
                    't' => <<~SQL.chomp
                      CREATE TABLE `t` (
                        `region` int DEFAULT NULL,
                        CONSTRAINT `fk_region` FOREIGN KEY (`region`,`co``de`) REFERENCES `accounts` (`region`, `code`) ON DELETE RESTRICT,
                        CONSTRAINT `fk_far` FOREIGN KEY (`far_id`) REFERENCES `other_app`.`accounts` (`id`) ON DELETE SET NULL ON UPDATE CASCADE
                      ) ENGINE=InnoDB
                    SQL
                  })
    end

    it 'returns them in name order, with composite keys and the name of another database' do
      expect(foreign_keys).to eq(
        [
          { table: 't', name: 'fk_far', columns: ['far_id'], foreign_schema: 'other_app', foreign_table: 'accounts', foreign_columns: ['id'],
            on_update: 'CASCADE', on_delete: 'SET NULL',
            definition: 'FOREIGN KEY (`far_id`) REFERENCES `other_app`.`accounts` (`id`) ON DELETE SET NULL ON UPDATE CASCADE' },
          { table: 't', name: 'fk_region', columns: %w[region co`de], foreign_schema: nil, foreign_table: 'accounts', foreign_columns: %w[region code],
            on_update: 'NO ACTION', on_delete: 'RESTRICT',
            definition: 'FOREIGN KEY (`region`, `co``de`) REFERENCES `accounts` (`region`, `code`) ON DELETE RESTRICT' }
        ]
      )
    end

    it 'names the columns as the table has them, which the server does after a load' do
      stub_tables({ 'c' => "CREATE TABLE `c` (\n  `x` int DEFAULT NULL,\n  CONSTRAINT `f` FOREIGN KEY (`x`) REFERENCES `p` (`ID`, `gone`)\n) ENGINE=InnoDB",
                    'p' => "CREATE TABLE `p` (\n  `Id` int NOT NULL,\n  PRIMARY KEY (`Id`)\n) ENGINE=InnoDB" })

      expect(foreign_keys.sole).to include(foreign_columns: %w[Id gone], definition: 'FOREIGN KEY (`x`) REFERENCES `p` (`Id`, `gone`)')
    end

    describe 'the settings in front of the tables' do
      let(:settings) { adapter.send(:foreign_key_settings, connection) }
      let(:parents) do
        { 'p' => "CREATE TABLE `p` (\n  `id` int NOT NULL,\n  PRIMARY KEY (`id`),\n  UNIQUE KEY `u` (`a`,`b`),\n  KEY `k` (`c`),\n  UNIQUE KEY `f` (`d`,(abs(`a`))),\n  UNIQUE KEY `g` (`e`(5))\n) ENGINE=InnoDB" }
      end

      # @param references [Array<String>] What the foreign keys of a table refer to
      # @return [Array<Boolean>] Whether MySQL 8.4 has to be asked to allow each of them
      def non_standard(references)
        references.map do |reference|
          stub_tables({ **parents, 'c' => "CREATE TABLE `c` (\n  `x` int DEFAULT NULL,\n  CONSTRAINT `f` FOREIGN KEY (`x`) REFERENCES #{reference}\n) ENGINE=InnoDB" })
          described_class.new(connection).send(:foreign_key_settings, connection).include?('SET restrict_fk_on_non_standard_key = OFF;')
        end
      end

      # The server looks for a unique key besides the one the foreign key itself uses
      it 'allow columns that refer to themselves, not a table that refers to its other columns' do
        table = lambda do |columns, foreign_columns|
          stub_tables({ 't' => "CREATE TABLE `t` (\n  `a` int NOT NULL,\n  `b` int NOT NULL,\n  `c` int DEFAULT NULL,\n  PRIMARY KEY (`a`,`b`),\n  KEY `k` (`a`,`b`),\n  " \
                               "CONSTRAINT `f` FOREIGN KEY (#{columns}) REFERENCES `t` (#{foreign_columns})\n) ENGINE=InnoDB" })
          described_class.new(connection).send(:foreign_key_settings, connection)
        end

        expect(table.call('`a`,`b`', '`a`,`b`')).to include('SET restrict_fk_on_non_standard_key = OFF;')
        expect(table.call('`a`,`c`', '`a`,`b`')).to eq(['SET foreign_key_checks = 0;'])
      end

      it 'switch the checks off: a table can refer to a later one, to itself, or to one that was dropped without them' do
        expect(settings).to eq(['SET foreign_key_checks = 0;'])
      end

      it 'ask MySQL 8.4 to allow keys to columns that are no complete key' do
        expect(non_standard(['`p` (`id`)', '`p` (`a`, `b`)', '`gone` (`id`)', '`p` (`a`)', '`p` (`c`)', '`p` (`d`)', '`p` (`e`)']))
          .to eq([false, false, false, true, true, true, true])
      end

      it 'ask for them in another database too, whose keys the dump does not hold' do
        keys = [['p', 'PRIMARY', 0, 'id'], ['p', 'f', 0, 'd'], ['p', 'f', 0, nil], ['p', 'k', 1, 'a'], ['p', 'u', 0, 'a'], ['p', 'u', 0, 'b'], ['no_unique', 'k', 1, 'c']]
        stub_rows(/FROM information_schema.STATISTICS .* ORDER BY TABLE_SCHEMA, TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX/, keys.map { |key| ['other_app', *key] })

        references = ['`p` (`id`)', '`p` (`a`, `b`)', '`hidden` (`id`)', '`p` (`a`)', '`p` (`d`)', '`no_unique` (`c`)']
        expect(non_standard(references.map { |key| "`other_app`.#{key}" })).to eq([false, false, false, true, true, true])
      end

      context 'with a server that has no such setting' do
        let(:version) { '8.0.46' }

        it 'ask for nothing' do
          expect(non_standard(['`p` (`a`)', '`p` (`c`)'])).to eq([false, false])
        end
      end
    end

    context 'with MariaDB, which assumes RESTRICT instead of NO ACTION' do
      let(:version) { '11.8.2-MariaDB' }

      it 'writes both actions' do
        stub_table(['`a` int(11) DEFAULT NULL', 'CONSTRAINT `fk` FOREIGN KEY (`a`) REFERENCES `t` (`a`) ON UPDATE NO ACTION'])

        expect(foreign_keys.pluck(:definition)).to eq(['FOREIGN KEY (`a`) REFERENCES `t` (`a`) ON DELETE RESTRICT ON UPDATE NO ACTION'])
      end
    end
  end

  describe '#with_dump_session' do
    let(:statements) { [] }

    before do
      stub_table(['`a` int DEFAULT NULL', 'KEY `i` (`a`)', 'CONSTRAINT `f` FOREIGN KEY (`a`) REFERENCES `b` (`id`)'])
      allow(connection).to receive(:execute) { |sql| statements << sql }
    end

    it 'reads each table once, with pinned settings it puts back' do
      result = adapter.with_dump_session(connection, nil) do
        %i[fetch_tables fetch_indexes fetch_foreign_keys].map { |fetch| adapter.public_send(fetch, connection).size }
      end

      expect(result).to eq([1, 1, 1])
      expect(connection).to have_received(:select_rows).with('SHOW CREATE TABLE `t`').once
      names = %w[
        sql_mode sql_quote_show_create character_set_client character_set_results collation_connection time_zone
        show_create_table_skip_secondary_engine show_create_table_verbosity show_gipk_in_create_table_and_information_schema
      ]
      expect(statements).to eq(
        [
          "SET #{names.map { |name| "@dump_#{name} = @@SESSION.#{name}" }.join(', ')}, " \
          "SESSION sql_mode = '', SESSION sql_quote_show_create = 1, SESSION character_set_client = utf8mb4, SESSION character_set_results = utf8mb4, " \
          "SESSION collation_connection = COLLATION(CONVERT('' USING utf8mb4)), SESSION time_zone = '+00:00', " \
          'SESSION show_create_table_skip_secondary_engine = 0, SESSION show_create_table_verbosity = 0, ' \
          'SESSION show_gipk_in_create_table_and_information_schema = 1',
          'SET SESSION character_set_results = binary', 'SET SESSION character_set_results = utf8mb4',
          "SET #{names.map { |name| "SESSION #{name} = @dump_#{name}" }.join(', ')}"
        ]
      )
    end

    it 'sends names as bytes over a connection of another character set, which the driver would convert or refuse' do
      definition = "CREATE TABLE `é` (\n  `a` int DEFAULT NULL\n) ENGINE=InnoDB"
      sent = []
      stub_rows(/FROM information_schema.TABLES/, [%w[é app InnoDB utf8mb4_bin] + ['BASE TABLE']])
      allow(connection).to receive(:select_rows).with(satisfy { |sql| sql.start_with?('SHOW') }) { |sql| sent << sql and [['é', definition]] }

      %w[utf8mb4 latin1].each do |character_set|
        stub_client_character_set(character_set)
        expect(described_class.new(connection).fetch_tables(connection).pluck(:name)).to eq(['é'])
      end
      expect(sent).to eq(['SHOW CREATE TABLE `é`', 'SHOW CREATE TABLE `é`'.b])
      expect(sent.map(&:encoding)).to eq([Encoding::UTF_8, Encoding::BINARY])
    end

    it 'forgets the definitions afterwards, also when the dump fails' do
      expect { adapter.with_dump_session(connection, nil) { raise 'failed' } }.to raise_error('failed')
      expect(statements.last).to start_with('SET SESSION sql_mode = @dump_sql_mode')

      stub_tables({})
      expect(tables).to eq([])
    end

    it 'pins the session for tables read outside of a dump as well' do
      expect(tables.size).to eq(1)
      expect(statements.first).to include("SESSION time_zone = '+00:00'")
    end

    context 'with a server that generates no invisible primary keys' do
      let(:version) { '10.6.18-MariaDB' }

      it 'leaves their setting alone' do
        adapter.with_dump_session(connection, nil) { nil }

        expect(statements).not_to include(/gipk|verbosity|secondary/)
      end
    end
  end

  describe '#without_comments' do
    it 'removes the comments of columns, indexes, tables and partitions, not text that looks like one' do
      sql = "`comment` int DEFAULT ' COMMENT ''x''' COMMENT 'it''s \\\\', KEY `a COMMENT 'b'` (`a`) COMMENT 'i') ROW_FORMAT=DYNAMIC COMMENT='t' " \
            "(PARTITION p0 COMMENT = 'p\\'' ENGINE = InnoDB)"

      expect(adapter.without_comments(sql))
        .to eq("`comment` int DEFAULT ' COMMENT ''x''', KEY `a COMMENT 'b'` (`a`)) ROW_FORMAT=DYNAMIC (PARTITION p0 ENGINE = InnoDB)")
    end
  end

  it 'has no comments section: the comments are part of the tables' do
    expect(adapter.supports_comments?).to be(false)
    expect(adapter.fetch_comments(connection)).to eq([])
  end
end
