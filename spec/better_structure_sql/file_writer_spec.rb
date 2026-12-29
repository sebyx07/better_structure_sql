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
      schema_dir.join('05_tables/notes.sql').write("COMMENT ON TABLE a IS 'See the line\n#{described_class::GENERATED_COMMENT}\n';")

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
      expect(files.call(:per_object)).to eq(%w[05_tables/a.sql 20_migrations/schema_migrations.sql])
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
      described_class.new(config).write_multi_file('schema', sections, "-- #{name}", manifest: %({"schema": "#{name}"}\n))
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

  describe 'the manifest' do
    let(:temp_dir)      { Dir.mktmpdir }
    let(:manifest_path) { File.join(temp_dir, 'db/schema/_manifest.json') }

    before { allow(Rails).to receive(:root).and_return(Pathname.new(temp_dir)) }
    after { FileUtils.rm_rf(temp_dir) }

    it 'is written with the files, and removed when a dump has none' do
      writer.write_multi_file('db/schema', { tables: statements('CREATE TABLE a ();') }, nil, manifest: '{}')
      expect(File.read(manifest_path)).to eq('{}')

      writer.write_multi_file('db/schema', { tables: statements('CREATE TABLE a ();') }, nil)
      expect(File.exist?(manifest_path)).to be false
    end
  end

  describe 'a write that fails' do
    let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
    let(:schema_dir) { temp_dir.join('schema') }

    before do
      allow(Rails).to receive(:root).and_return(temp_dir)
      config.file_layout = :per_object
      write('old', %w[a b gone])
    end

    after { FileUtils.rm_rf(temp_dir) }

    def write(version, tables)
      sections = { tables: tables.map { |name| statement(name, "CREATE TABLE #{name} (#{version} int);") }, indexes: [statement('a', "CREATE INDEX #{version} ON a;")] }
      writer.write_multi_file('schema', sections, "-- #{version}", manifest: version)
    end

    # Every file, temporary ones included
    def files
      Dir.glob('**/*', File::FNM_DOTMATCH, base: temp_dir).select { |path| temp_dir.join(path).file? }.index_with { |path| temp_dir.join(path).binread }
    end

    # Unlike a directory without write permission, it fails for root as well
    it 'leaves the complete dump that was there when the disk is full, wherever that happens' do
      before = files

      (1..5).each do |file|
        written = 0
        allow(File).to receive(:open).and_wrap_original do |open, *arguments, **options, &block|
          next open.call(*arguments, **options, &block) unless arguments.first.to_s.end_with?('.tmp') && (written += 1) == file

          open.call(*arguments, **options) { |handle| handle.write('CREATE TAB') }
          raise Errno::ENOSPC
        end

        expect { write('new', %w[a b c]) }.to raise_error(BetterStructureSql::FileError, /\ACannot write the schema to schema: No space left on device/), "file #{file}"
        expect(files).to eq(before)
      end
    end

    it 'leaves the complete dump that was there when a directory has the name of a file' do
      schema_dir.join('05_tables/c.sql').mkpath
      before = files

      expect { write('new', %w[a b c]) }.to raise_error(BetterStructureSql::FileError, /\ACannot write the schema to schema: Is a directory/)
      expect(files).to eq(before)
    end

    it 'does not take a directory named like a file for one of an earlier dump' do
      schema_dir.join('05_tables/000009.sql').mkpath
      schema_dir.join('05_tables/other.sql').mkpath

      write('new', %w[a])

      expect(files.keys).to contain_exactly('schema/_header.sql', 'schema/_manifest.json', 'schema/05_tables/a.sql', 'schema/06_indexes/a.sql')
    end

    # A process that is killed runs no ensure, but Interrupt stops at the same places
    it 'does not leave files of two dumps that would load, wherever it is interrupted' do
      complete = [files]
      write('new', %w[a b c])
      complete << files
      interruptions = 0

      loop do
        write('old', %w[a b gone])
        renames = 0
        allow(File).to receive(:rename).and_wrap_original do |rename, *paths|
          raise Interrupt if (renames += 1) > interruptions

          rename.call(*paths)
        end
        write('new', %w[a b c])
        break
      rescue Interrupt
        interruptions += 1
        RSpec::Mocks.space.proxy_for(File).reset
        next if complete.include?(files)

        expect { BetterStructureSql::SchemaLoader.new(config).load('schema') }
          .to raise_error(BetterStructureSql::SchemaLoader::LoadError, %r{schema/_header\.sql:1: the file ends within a comment}), "after #{interruptions - 1} files"
      end

      expect(interruptions).to eq(7) # the header twice, three tables, an index, the manifest
      expect(complete.last).to eq(files)
    end

    it 'removes what a dump that was killed left behind' do
      schema_dir.join('05_tables/.better_structure_sql-0123456789abcdef.tmp').write('CREATE TAB')
      schema_dir.join('.better_structure_sql-0123456789abcdef.tmp').write('--')

      write('new', %w[a])

      expect(files.keys.grep(/tmp/)).to be_empty
    end

    it 'names the path that is a file instead of a directory, or the other way round' do
      temp_dir.join('occupied').write('')
      temp_dir.join('structure.sql').mkpath

      expect { writer.write_multi_file('occupied', {}, nil) }.to raise_error(BetterStructureSql::FileError, /\ACannot write the schema to occupied: File exists/)
      expect { writer.write_single_file('structure.sql', '--') }.to raise_error(BetterStructureSql::FileError, /\ACannot write the schema to structure.sql: Is a directory/)
    end
  end

  describe 'symbolic links' do
    let(:temp_dir) { Pathname.new(Dir.mktmpdir) }

    before { allow(Rails).to receive(:root).and_return(temp_dir) }
    after { FileUtils.rm_rf(temp_dir) }

    it 'are followed, not replaced by a file' do
      temp_dir.join('shared').mkpath
      temp_dir.join('structure.sql').make_symlink('shared/structure.sql')

      %w[first second].each do |content|
        writer.write_single_file('structure.sql', content)

        expect(temp_dir.join('structure.sql')).to be_symlink
        expect(temp_dir.join('shared/structure.sql').read).to eq(content)
      end
    end

    it 'to section directories stay when the section is empty' do
      temp_dir.join('shared').mkpath
      temp_dir.join('schema').mkpath
      temp_dir.join('schema/08_views').make_symlink('../shared')

      writer.write_multi_file('schema', { views: statements('CREATE VIEW v;') }, nil)
      expect(temp_dir.join('shared/000001.sql')).to exist
      writer.write_multi_file('schema', {}, nil)

      expect(temp_dir.join('schema/08_views')).to be_symlink
      expect(temp_dir.join('shared').children).to be_empty
    end
  end

  describe 'permissions' do
    let(:temp_dir) { Pathname.new(Dir.mktmpdir) }

    before { allow(Rails).to receive(:root).and_return(temp_dir) }

    after { FileUtils.rm_rf(temp_dir) }

    def mode(path) = format('%o', temp_dir.join(path).stat.mode & 0o777)

    it 'are those of the file that is replaced, and of the umask for a new one' do
      temp_dir.join('structure.sql').write('')
      temp_dir.join('structure.sql').chmod(0o604)
      umask = File.umask(0o027)
      begin
        writer.write_single_file('structure.sql', 'new')
        writer.write_single_file('other.sql', 'new')
      ensure
        File.umask(umask)
      end

      expect([mode('structure.sql'), mode('other.sql')]).to eq(%w[604 640])
    end

    # EPERM: a file that the host's user wrote, replaced in a container by another one. EINVAL: the user namespace has no such owner
    [Errno::EPERM, Errno::EACCES, Errno::EINVAL, Errno::EOPNOTSUPP, Errno::ENOSYS].each do |error|
      it "are kept when the owner cannot be: #{error}" do
        temp_dir.join('structure.sql').write('')
        temp_dir.join('structure.sql').chmod(0o664)
        allow(File).to receive(:chown).and_raise(error)

        writer.write_single_file('structure.sql', 'new')

        expect(mode('structure.sql')).to eq('664')
      end

      # SMB, Azure Files, Windows drives in WSL: every file has the owner and the mode of the mount
      it "do not stop the dump when the mode cannot be kept: #{error}" do
        temp_dir.join('structure.sql').write('')
        allow(File).to receive(:chmod).and_raise(error)

        writer.write_single_file('structure.sql', 'new')
        2.times { |run| writer.write_multi_file('schema', { tables: statements("CREATE TABLE a#{run} ();") }, "-- #{run}") }

        expect(temp_dir.join('structure.sql').read).to eq('new')
        expect(temp_dir.join('schema/05_tables/000001.sql').read).to eq("CREATE TABLE a1 ();\n")
        expect(temp_dir.join('schema/_header.sql').read).to eq("-- 1\n")
      end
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

      expect { writer.write_single_file('db/structure.sql', '-- new dump') }.to raise_error(BetterStructureSql::FileError, /No space left/)
      expect(File.read(file_path)).to eq('-- complete previous dump')
    end

    it 'writes the bytes it is given, whatever the default encodings are' do
      encodings = [Encoding.default_external, Encoding.default_internal]
      silence_warnings do
        Encoding.default_external = Encoding::ISO_8859_1
        Encoding.default_internal = Encoding::UTF_8
        writer.write_single_file('db/structure.sql', "-- caf\u00e9 \u2713\r\n")
      ensure
        Encoding.default_external, Encoding.default_internal = encodings
      end

      expect(File.binread(file_path)).to eq("-- caf\u00e9 \u2713\r\n".b)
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
        writer.write_multi_file('schema', sections, "-- caf\u00e9", manifest: '{}')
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
