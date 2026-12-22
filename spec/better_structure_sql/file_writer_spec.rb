# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::FileWriter do
  let(:config) { BetterStructureSql::Configuration.new }
  let(:writer) { described_class.new(config) }

  def statement(name, sql, level: 0)
    BetterStructureSql::Statement.new(name:, sql:, level:)
  end

  # Statements that only matter for their SQL
  def statements(*sql)
    sql.map { |text| statement('object', text) }
  end

  describe '#detect_output_mode' do
    it 'detects directory paths as multi-file' do
      expect(writer.detect_output_mode('db/schema')).to eq(:multi_file)
    end

    it 'detects paths ending with slash as multi-file' do
      expect(writer.detect_output_mode('db/schema/')).to eq(:multi_file)
    end

    it 'detects .sql files as single-file' do
      expect(writer.detect_output_mode('db/structure.sql')).to eq(:single_file)
    end

    it 'detects .rb files as single-file' do
      expect(writer.detect_output_mode('db/schema.rb')).to eq(:single_file)
    end
  end

  describe '#write_single_file' do
    let(:temp_dir) { Dir.mktmpdir }
    let(:file_path) { File.join(temp_dir, 'test.sql') }

    after { FileUtils.rm_rf(temp_dir) }

    it 'writes content to specified file' do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      content = 'CREATE TABLE users (id bigint);'

      writer.write_single_file('test.sql', content)

      expect(File.read(file_path)).to eq(content)
    end

    it 'creates parent directories if needed' do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      nested_path = 'nested/dir/test.sql'

      writer.write_single_file(nested_path, 'content')

      expect(File.exist?(File.join(temp_dir, nested_path))).to be true
    end
  end

  describe '#write_multi_file' do
    let(:temp_dir) { Dir.mktmpdir }
    let(:base_path) { 'db/schema' }
    let(:header)    { "SET client_encoding = 'UTF8';" }
    let(:sections) do
      {
        extensions: statements('CREATE EXTENSION pgcrypto;'),
        types: statements("CREATE TYPE user_role AS ENUM ('admin', 'user');"),
        tables: statements('CREATE TABLE users (id bigint);', 'CREATE TABLE posts (id bigint);')
      }
    end

    before { allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir)) }
    after { FileUtils.rm_rf(temp_dir) }

    it 'creates directory structure' do
      writer.write_multi_file(base_path, sections, header)

      expect(Dir.exist?(File.join(temp_dir, base_path, '01_extensions'))).to be true
      expect(Dir.exist?(File.join(temp_dir, base_path, '02_types'))).to be true
      expect(Dir.exist?(File.join(temp_dir, base_path, '05_tables'))).to be true
    end

    it 'writes header file' do
      writer.write_multi_file(base_path, sections, header)

      header_content = File.read(File.join(temp_dir, base_path, '_header.sql'))
      expect(header_content).to eq("#{header}\n")
    end

    it 'writes numbered SQL files' do
      writer.write_multi_file(base_path, sections, header)

      expect(File.exist?(File.join(temp_dir, base_path, '01_extensions', '000001.sql'))).to be true
      expect(File.exist?(File.join(temp_dir, base_path, '02_types', '000001.sql'))).to be true
      expect(File.exist?(File.join(temp_dir, base_path, '05_tables', '000001.sql'))).to be true
    end

    it 'returns file map for manifest' do
      file_map = writer.write_multi_file(base_path, sections, header)

      expect(file_map).to be_a(Hash)
      expect(file_map.keys).to include('01_extensions/000001.sql')
      expect(file_map.keys).to include('02_types/000001.sql')
    end

    it 'chunks sections exceeding max lines' do
      config.max_lines_per_file = 2
      large_sections = {
        tables: statements(
          "CREATE TABLE t1 (id bigint);\n",
          "CREATE TABLE t2 (id bigint);\n",
          "CREATE TABLE t3 (id bigint);\n"
        )
      }

      writer.write_multi_file(base_path, large_sections, header)

      # Should create multiple files
      tables_dir = File.join(temp_dir, base_path, '05_tables')
      files = Dir.glob(File.join(tables_dir, '*.sql'))
      expect(files.length).to be >= 2
    end
  end

  describe '#write_multi_file with a previous dump on disk' do
    let(:temp_dir) { Dir.mktmpdir }
    let(:base_path)  { 'db/schema' }
    let(:schema_dir) { Pathname.new(temp_dir).join(base_path) }

    before do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      config.max_lines_per_file = 1
      writer.write_multi_file(
        base_path,
        { tables: statements('CREATE TABLE a (id bigint);', 'CREATE TABLE b (id bigint);'), views: statements('CREATE VIEW v AS SELECT 1;') },
        '-- header'
      )
    end

    after { FileUtils.rm_rf(temp_dir) }

    it 'removes chunk files the smaller dump no longer produces' do
      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);'), views: statements('CREATE VIEW v AS SELECT 1;') }, '-- header')

      expect(schema_dir.join('05_tables').children.map { |f| f.basename.to_s }).to eq(['000001.sql'])
    end

    it 'removes directories of sections that no longer exist' do
      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);') }, '-- header')

      expect(schema_dir.join('08_views')).not_to exist
    end

    it 'keeps files it does not own' do
      FileUtils.touch(schema_dir.join('_schema_cache.yml'))
      FileUtils.touch(schema_dir.join('05_tables', 'NOTES.md'))

      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);') }, '-- header')

      expect(schema_dir.join('_schema_cache.yml')).to exist
      expect(schema_dir.join('05_tables', 'NOTES.md')).to exist
    end

    it 'keeps hand-written SQL files and directories, even in or next to a section directory' do
      hand_written = %w[05_tables/grants.sql 08_views/custom.sql 13_custom/000001.sql 99_custom/seed.sql]
      hand_written.each do |path|
        FileUtils.mkdir_p(schema_dir.join(path).dirname)
        schema_dir.join(path).write('SELECT 1;')
      end

      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);') }, '-- header')

      expect(hand_written.map { |path| schema_dir.join(path) }).to all(exist)
      expect(schema_dir.join('08_views', '000001.sql')).not_to exist
    end

    it 'removes section directories only an older version of the gem wrote' do
      FileUtils.mkdir_p(schema_dir.join('10_migrations'))
      schema_dir.join('10_migrations', '000001.sql').write('INSERT INTO schema_migrations;')

      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);') }, '-- header')

      expect(schema_dir.join('10_migrations')).not_to exist
    end

    it 'writes an empty header when the adapter has none' do
      writer.write_multi_file(base_path, { tables: statements('CREATE TABLE a (id bigint);') }, nil)

      expect(schema_dir.join('_header.sql').read).to eq('')
    end
  end

  describe '#write_multi_file with one file per object' do
    let(:temp_dir)   { Dir.mktmpdir }
    let(:base_path)  { 'db/schema' }
    let(:schema_dir) { Pathname.new(temp_dir).join(base_path) }

    before do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      config.file_layout = :per_object
    end

    after { FileUtils.rm_rf(temp_dir) }

    def write(sections)
      writer.write_multi_file(base_path, sections, '-- header')
    end

    # Names of the files a list of (level, object name) pairs is written to
    def file_names(*objects)
      write(tables: objects.map { |level, name| statement(name, "-- #{name.inspect}", level:) }).keys.map { |path| File.basename(path) }
    end

    it 'names each file after its object and groups what belongs to one table' do
      file_map = write(
        tables: [statement('posts', 'CREATE TABLE posts ();'), statement('users', 'CREATE TABLE users ();')],
        indexes: [
          statement('users', 'CREATE INDEX a ON users (a);'),
          statement('posts', 'CREATE INDEX b ON posts (b);'),
          statement('users', 'ALTER TABLE users CLUSTER ON a;')
        ]
      )

      expect(file_map.keys).to eq(%w[05_tables/posts.sql 05_tables/users.sql 06_indexes/posts.sql 06_indexes/users.sql])
      expect(schema_dir.join('06_indexes/users.sql').read).to eq(<<~SQL)
        -- Generated by better_structure_sql. The next dump overwrites changes made here.

        CREATE INDEX a ON users (a);

        ALTER TABLE users CLUSTER ON a;
      SQL
    end

    it 'keeps schema_migrations in chunks' do
      config.max_lines_per_file = 1

      file_map = write(migrations: [statement('schema_migrations', 'INSERT 1;'), statement('schema_migrations', 'INSERT 2;')])

      expect(file_map).to eq('20_migrations/000001.sql' => 'INSERT 1;', '20_migrations/000002.sql' => 'INSERT 2;')
    end

    it 'names files so that their byte order is the order of (level, name)' do
      levels = [0, 1, 2, 9, 10, 11, 99, 100]
      expected = %w[0_first a zzz].product(levels).sort_by { |name, level| [level, name] }
                                  .map { |name, level| "-- #{name.inspect} at #{level}" }

      write(views: %w[zzz a 0_first].product(levels.reverse).map { |name, level| statement(name, "-- #{name.inspect} at #{level}", level:) })

      in_load_order = schema_dir.glob('08_views/*.sql').sort_by { |path| path.basename.to_s.b }
      expect(in_load_order.map { |path| path.read.lines.last.chomp }).to eq(expected)
    end

    it 'marks only the objects that need others of their directory' do
      expect(file_names([0, 'vehicles'], [1, 'cars'], [12, 'sports_cars'])).to eq(%w[vehicles.sql ~1-cars.sql ~~12-sports_cars.sql])
    end

    it 'keeps a file name when other objects are added' do
      before = file_names([0, 'Users'], [1, 'cars'])

      expect(file_names([0, 'Users'], [0, 'users'], [0, 'a b'], [1, 'cars'], [1, 'Cars'])).to include(*before)
    end

    it 'keeps function overloads in one file, in load order' do
      file_map = write(functions: [statement('area', 'CREATE FUNCTION area(int);'), statement('area', 'CREATE FUNCTION area(text);')])

      expect(file_map.keys).to eq(['03_functions/area.sql'])
      expect(file_map.values.first).to end_with("CREATE FUNCTION area(int);\n\nCREATE FUNCTION area(text);")
    end

    it 'gives every awkward name its own file, portable and inside the section directory' do
      names = [
        'users', 'Users', 'USERS', 'user s', 'user/s', 'user.s', 'user-s', 'user"s', "user\ns", "user\0s", '../../users', '/etc/passwd',
        '.', '..', '', ' ', '-', '~', '~1-users', 'é', "e\u0301", '顧客', '注文', 'con', 'CON', 'nul', 'com1', 'lpt9', 'COM¹',
        'x' * 100, 'x' * 101, 'x' * 5000, "#{'x' * 5000}y", 'é' * 200
      ]

      files = file_names(*names.map { |name| [0, name] })

      expect(files.map(&:downcase).uniq.size).to eq(names.size)
      expect(files).to all(match(/\A[a-z0-9_-]+\.sql\z/).and(satisfy { |file| file.bytesize <= 120 }))
      expect(files.grep(/\A(?:con|prn|aux|nul|com\d|lpt\d)\./)).to be_empty
      expect(Dir.children(schema_dir.join('05_tables'))).to match_array(files)
      expect(Dir.children(temp_dir)).to eq(['db'])
    end

    it 'keeps an escaped name readable and stable' do
      expect(file_names([0, 'OrderItems'], [0, 'con'], [0, 'x' * 101]))
        .to contain_exactly('orderitems-ba2091d2.sql', 'con-1143da2b.sql', "#{'x' * 100}-c675a2e6.sql")
    end

    it 'removes the files of objects that are gone, not hand-written ones' do
      write(tables: [statement('a', 'CREATE TABLE a ();'), statement('B', 'CREATE TABLE "B" ();')], views: [statement('v', 'CREATE VIEW v;')])
      schema_dir.join('05_tables/grants.sql').write('GRANT SELECT ON a TO b;')

      write(tables: [statement('a', 'CREATE TABLE a ();')])

      expect(Dir.children(schema_dir.join('05_tables'))).to contain_exactly('a.sql', 'grants.sql')
      expect(schema_dir.join('08_views')).not_to exist
    end

    it 'keeps a file with a second dot in its name, also when the comment was copied into it' do
      write(tables: [statement('a', 'CREATE TABLE a ();')])
      FileUtils.mv(schema_dir.join('05_tables/a.sql'), schema_dir.join('05_tables/a.custom.sql'))

      write(tables: [statement('a', 'CREATE TABLE a ();')])

      expect(Dir.children(schema_dir.join('05_tables'))).to contain_exactly('a.sql', 'a.custom.sql')
    end

    it 'keeps a hand-written file that quotes the comment' do
      schema_dir.join('05_tables').mkpath
      schema_dir.join('05_tables/notes.sql').write("COMMENT ON TABLE a IS 'See the line\n  #{described_class::GENERATED_COMMENT}';")

      write(tables: [statement('a', 'CREATE TABLE a ();')])

      expect(Dir.children(schema_dir.join('05_tables'))).to contain_exactly('a.sql', 'notes.sql')
    end

    it 'refuses to replace hand-written files, names them all and writes nothing' do
      write(tables: [statement('jobs', 'CREATE TABLE jobs ();')])
      by_hand = { '05_tables/logs.sql' => 'CREATE TABLE logs ();', '06_indexes/jobs.sql' => 'CREATE INDEX nightly ON jobs (id);' }
      by_hand.each do |path, sql|
        FileUtils.mkdir_p(schema_dir.join(path).dirname)
        schema_dir.join(path).write(sql)
      end
      files = -> { schema_dir.glob('**/*').select(&:file?).to_h { |path| [path.to_s, path.read] } }
      before = files.call

      expect do
        write(tables: [statement('jobs', 'CREATE TABLE jobs (id int);'), statement('logs', 'CREATE TABLE logs ();')],
              indexes: [statement('jobs', 'CREATE INDEX nightly ON jobs (id);')])
      end.to raise_error(BetterStructureSql::FileError, <<~MESSAGE.strip)
        better_structure_sql did not write these files, but the dump needs their names:
          db/schema/05_tables/logs.sql
          db/schema/06_indexes/jobs.sql
        Rename them, for example to logs.custom.sql (the gem never writes a name with a second dot), or delete them
      MESSAGE
      expect(files.call).to eq(before)
    end

    it 'replaces a generated file with a merge conflict around its first line' do
      sections = { tables: [statement('a', 'CREATE TABLE a ();')] }
      write(sections)
      generated = schema_dir.join('05_tables/a.sql').read
      schema_dir.join('05_tables/a.sql').write("<<<<<<< HEAD\n#{generated}=======\n#{generated}>>>>>>> main\n")

      write(sections)

      expect(schema_dir.join('05_tables/a.sql').read).to eq(generated)
    end

    it 'leaves only the files of the new layout when the layout changes' do
      sections = { tables: [statement('a', 'CREATE TABLE a ();')], migrations: [statement('schema_migrations', 'INSERT 1;')] }
      files = lambda do |layout|
        config.file_layout = layout
        write(sections)
        schema_dir.glob('*/*').map { |path| path.relative_path_from(schema_dir).to_s }.sort
      end

      expect(files.call(:chunked)).to eq(%w[05_tables/000001.sql 20_migrations/000001.sql])
      expect(files.call(:per_object)).to eq(%w[05_tables/a.sql 20_migrations/000001.sql])
      expect(files.call(:chunked)).to eq(%w[05_tables/000001.sql 20_migrations/000001.sql])
    end
  end

  describe '#write_multi_file next to another dump' do
    let(:temp_dir)   { Dir.mktmpdir }
    let(:schema_dir) { Pathname.new(temp_dir).join('schema') }

    before do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      config.file_layout = :per_object
    end

    after { FileUtils.rm_rf(temp_dir) }

    # A dump of 40 tables, 20 of them in both schemas
    def dump(name, tables)
      sections = { tables: tables.map { |index| statement("t#{index}", "CREATE TABLE t#{index} (#{name} int);") } }
      described_class.new(config).write_multi_file('schema', sections, "-- #{name}") { %({"schema": "#{name}"}\n) }
    end

    def files
      schema_dir.glob('**/*').select(&:file?).to_h { |path| [path.relative_path_from(schema_dir).to_s, path.read] }
    end

    it 'leaves one complete dump, manifest included' do
      schemas = { 'one' => 0...40, 'two' => 20...60 }
      complete = schemas.map do |name, tables|
        dump(name, tables)
        files
      end

      results = Array.new(15) do
        schemas.map { |name, tables| Thread.new { dump(name, tables) } }.each(&:join)
        files
      end

      expect(results).to all(satisfy { |result| complete.include?(result) })
    end

    it 'ignores a stale file that something else removes at the same moment' do
      dump('one', 0...2)
      allow(File).to receive(:delete).and_wrap_original do |delete, path|
        FileUtils.rm(path)
        delete.call(path)
      end

      dump('one', 0...1)

      expect(files.keys).to contain_exactly('_header.sql', '_manifest.json', '05_tables/t0.sql')
    end
  end

  describe '.generated_files' do
    let(:schema_dir) { Pathname.new(Dir.mktmpdir) }

    after { FileUtils.rm_rf(schema_dir) }

    it 'lists what a dump of any version wrote, in load order, and nothing written by hand' do
      comment = described_class::GENERATED_COMMENT
      {
        '_header.sql' => '', '05_tables/000001.sql' => '', '05_tables/users.sql' => comment, '05_tables/grants.sql' => 'GRANT', '05_tables/users.custom.sql' => comment,
        '10_migrations/000001.sql' => '', '30_custom/000001.sql' => 'GRANT'
      }.each do |path, content|
        FileUtils.mkdir_p(schema_dir.join(path).dirname)
        schema_dir.join(path).write(content)
      end

      expect(described_class.generated_files(schema_dir)).to eq(%w[_header.sql 05_tables/000001.sql 05_tables/users.sql 10_migrations/000001.sql])
    end
  end

  describe '#write_manifest' do
    let(:temp_dir)      { Dir.mktmpdir }
    let(:manifest_path) { File.join(temp_dir, 'db/schema/_manifest.json') }

    before do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      FileUtils.mkdir_p(File.dirname(manifest_path))
    end

    after { FileUtils.rm_rf(temp_dir) }

    it 'writes the manifest content' do
      writer.write_manifest('db/schema', '{}')

      expect(File.read(manifest_path)).to eq('{}')
    end

    it 'removes a leftover manifest when there is no content' do
      File.write(manifest_path, '{"total_files": 99}')

      writer.write_manifest('db/schema', nil)

      expect(File.exist?(manifest_path)).to be false
    end
  end

  describe 'atomic writes' do
    let(:temp_dir) { Dir.mktmpdir }
    let(:file_path) { File.join(temp_dir, 'db/structure.sql') }

    before do
      allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir))
      writer.write_single_file('db/structure.sql', '-- complete previous dump')
    end

    after { FileUtils.rm_rf(temp_dir) }

    it 'leaves the previous file intact and raises when the write cannot complete' do
      allow(File).to receive(:rename).and_raise(Errno::ENOSPC)

      expect { writer.write_single_file('db/structure.sql', '-- new dump') }.to raise_error(Errno::ENOSPC)
      expect(File.read(file_path)).to eq('-- complete previous dump')
    end

    it 'replaces the file content on success' do
      writer.write_single_file('db/structure.sql', '-- new dump')

      expect(File.read(file_path)).to eq('-- new dump')
      expect(Dir.children(File.dirname(file_path))).to eq(['structure.sql'])
    end
  end

  describe 'unchanged content' do
    let(:temp_dir) { Dir.mktmpdir }
    let(:past)     { Time.utc(2001) }

    before { allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir)) }
    after { FileUtils.rm_rf(temp_dir) }

    # Dumps, ages every file, dumps again
    # @return [Array<String>] Files the second dump rewrote
    def rewritten(sections_before, sections_after)
      write = lambda do |sections|
        writer.write_multi_file('schema', sections, "-- caf\u00e9")
        writer.write_manifest('schema', '{}')
        writer.write_single_file('structure.sql', sections.values.flatten.map(&:sql).join)
      end
      files = -> { Dir.glob('**/*', base: temp_dir).select { |path| File.file?(File.join(temp_dir, path)) } }

      write.call(sections_before)
      files.call.each { |path| File.utime(past, past, File.join(temp_dir, path)) }
      write.call(sections_after)
      files.call.reject { |path| File.mtime(File.join(temp_dir, path)) == past }
    end

    it 'does not rewrite any file, whatever its encoding' do
      sections = { tables: statements("CREATE TABLE \"caf\u00e9\" ();"), views: statements('CREATE VIEW v;'.b) }

      expect(rewritten(sections, sections)).to be_empty
    end

    it 'rewrites only the files whose bytes changed, also when their size did not' do
      expect(rewritten({ tables: statements('CREATE TABLE a ();'), views: statements('CREATE VIEW v;') },
                       { tables: statements('CREATE TABLE b ();'), views: statements('CREATE VIEW v;') }))
        .to contain_exactly('schema/05_tables/000001.sql', 'structure.sql')
    end
  end

  describe '#chunk_section (private)' do
    it 'counts the blank separator lines so written files stay within the limit' do
      objects = Array.new(600) { |i| "CREATE INDEX i#{i} ON t (c#{i});" }

      chunks = writer.send(:chunk_section, objects, 500)

      written_line_counts = chunks.map { |chunk| chunk.join("\n\n").lines.count }
      expect(written_line_counts.max).to be <= 550
      expect(chunks.flatten).to eq(objects)
    end

    it 'keeps an object of exactly max lines in a file of its own without splitting it' do
      exact = (['line'] * 500).join("\n")
      chunks = writer.send(:chunk_section, [exact, 'SELECT 2;'], 500)

      expect(chunks).to eq([[exact], ['SELECT 2;']])
    end

    it 'returns no chunks for an empty section' do
      expect(writer.send(:chunk_section, [], 500)).to eq([])
    end

    it 'creates single chunk when under limit' do
      objects = ['CREATE TABLE t1 (id bigint);']
      chunks = writer.send(:chunk_section, objects, 500)

      expect(chunks.length).to eq(1)
      expect(chunks.first).to eq(objects)
    end

    it 'splits into multiple chunks when exceeding overflow threshold' do
      # Create objects that will exceed 500 * 1.1 = 550 lines
      object1 = "line\n" * 400 # 400 lines
      object2 = "line\n" * 200 # 200 lines (total 600 > 550)
      objects = [object1, object2]

      chunks = writer.send(:chunk_section, objects, 500)

      expect(chunks.length).to eq(2)
    end

    it 'gives large single object its own file' do
      # Object larger than max_lines gets dedicated file
      large_object = "line\n" * 600
      small_object = "line\n" * 100
      objects = [large_object, small_object]

      chunks = writer.send(:chunk_section, objects, 500)

      expect(chunks.length).to eq(2)
      expect(chunks[0]).to eq([large_object]) # Large object alone
      expect(chunks[1]).to eq([small_object]) # Small object alone
    end

    it 'allows overflow within threshold' do
      # 450 + 80 = 530 lines, which is within 500 * 1.1 = 550
      object1 = "line\n" * 450
      object2 = "line\n" * 80
      objects = [object1, object2]

      chunks = writer.send(:chunk_section, objects, 500)

      expect(chunks.length).to eq(1) # Both fit in one chunk
      expect(chunks.first).to contain_exactly(object1, object2)
    end
  end
end
