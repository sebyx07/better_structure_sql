# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'zlib'

RSpec.describe BetterStructureSql::ZipGenerator do
  let(:temp_dir)   { Dir.mktmpdir }
  let(:target_dir) { File.join(temp_dir, 'target') }

  after { FileUtils.rm_rf(temp_dir) }

  # Writes an archive byte by byte: rubyzip refuses to write most hostile ones
  #
  # @param entries [Array<Hash>] :name, :data, and optionally :declared_size and :mode
  def raw_zip(*entries)
    body = +''.b
    directory = +''.b
    entries.each do |entry|
      name, data = entry.values_at(:name, :data).map(&:b)
      offset = body.bytesize
      deflated = Zlib::Deflate.new(nil, -Zlib::MAX_WBITS).deflate(data, Zlib::FINISH)
      header = [20, 0, 8, 0, 33, Zlib.crc32(data), deflated.bytesize, entry.fetch(:declared_size, data.bytesize), name.bytesize, 0].pack('v5V3v2')
      body << "PK\x03\x04" << header << name << deflated
      directory << "PK\x01\x02\x14\x03" << header
      directory << [0, 0, 0, entry.fetch(:mode, 0o100644) << 16, offset].pack('v3V2') << name
    end
    body + directory + "PK\x05\x06".b + [0, 0, entries.size, entries.size, directory.bytesize, body.bytesize, 0].pack('v4V2v')
  end

  def undeflatable_zip
    zip = raw_zip(name: 'a.sql', data: 'CREATE TABLE a ();')
    zip.tap { zip.setbyte(zip.index('a.sql') + 'a.sql'.bytesize, 0xff) } # An invalid deflate block type
  end

  # The header in front of the file says that another field, of two bytes, follows the name
  def wrong_header_zip
    described_class.create_from_file_map('a.sql' => 'SELECT 1;' * 20).tap { |zip| zip.setbyte(28, 2) }
  end

  def altered_zip
    zip = raw_zip(name: 'a.sql', data: 'CREATE TABLE a ();')
    checksum = [Zlib.crc32('CREATE TABLE a ();')].pack('V')
    zip.gsub(checksum, [Zlib.crc32('CREATE TABLE b ();')].pack('V'))
  end

  def files_in(directory)
    Dir.glob('**/*', File::FNM_DOTMATCH, base: directory)
       .select { |name| File.file?(File.join(directory, name)) }
       .index_with { |name| File.read(File.join(directory, name)) }
  end

  describe '.extract_to_directory' do
    it 'round-trips a file map' do
      file_map = { '05_tables/000001.sql' => "CREATE TABLE a ();\n", '_header.sql' => "SET x;\n" }

      described_class.extract_to_directory(described_class.create_from_file_map(file_map), target_dir)

      expect(files_in(target_dir)).to eq(file_map)
    end

    it 'overwrites files already present in the target directory' do
      FileUtils.mkdir_p(target_dir)
      File.write(File.join(target_dir, '_header.sql'), 'stale')

      described_class.extract_to_directory(raw_zip(name: '_header.sql', data: 'fresh'), target_dir)

      expect(files_in(target_dir)).to eq('_header.sql' => 'fresh')
    end

    it 'writes a name that occurs twice once' do
      zip = raw_zip({ name: 'a.sql', data: '1' }, { name: 'a.sql', data: '2' })

      described_class.extract_to_directory(zip, target_dir)

      expect(files_in(target_dir).keys).to eq(['a.sql'])
    end

    {
      'a parent directory' => '../escaped.sql',
      'a sibling directory sharing the prefix of the target' => '../target-sibling/escaped.sql',
      'a parent directory behind a subdirectory' => '05_tables/../../escaped.sql',
      'a parent directory that stays inside the target' => '05_tables/../escaped.sql',
      'an absolute path' => '/escaped.sql',
      'a backslash, a separator on Windows' => '..\\escaped.sql',
      'a current directory segment' => './escaped.sql',
      'an empty segment' => '05_tables//escaped.sql',
      'a null byte' => "escaped.sql\0.txt",
      'a file name longer than file systems accept' => "#{'n' * 256}.sql",
      'a path longer than any the gem writes' => "#{'d/' * 600}escaped.sql",
      'no name' => ''
    }.each do |description, name|
      it "refuses an entry with #{description}, and writes nothing" do
        zip = raw_zip({ name: 'ok.sql', data: 'SELECT 1;' }, { name:, data: 'DROP TABLE users;' })

        expect { described_class.extract_to_directory(zip, target_dir) }
          .to raise_error(described_class::ZipError, /Unsafe entry in ZIP/)
        expect(files_in(temp_dir)).to be_empty
      end
    end

    it 'refuses a file that another entry needs as a directory, and writes nothing' do
      [%w[a a/b.sql], %w[a/b.sql a], %w[05_tables/a 05_tables/a/b/c.sql]].each do |names|
        zip = raw_zip({ name: 'ok.sql', data: 'SELECT 1;' }, *names.map { |name| { name:, data: 'SELECT 2;' } })

        expect { described_class.extract_to_directory(zip, target_dir) }
          .to raise_error(described_class::ZipError, /Unsafe entry in ZIP: "#{names.min_by(&:length)}"/)
        expect(files_in(temp_dir)).to be_empty
      end
    end

    it 'accepts names that only start alike' do
      names = %w[05_tables/a 05_tables/a-b.sql 05_tables/a.sql 05_tables_old/a]

      described_class.extract_to_directory(raw_zip(*names.map { |name| { name:, data: '' } }), target_dir)

      expect(files_in(target_dir).keys).to match_array(names)
    end

    it 'refuses a symbolic link, and writes nothing' do
      zip = raw_zip({ name: 'link', data: temp_dir, mode: 0o120777 }, { name: 'link/escaped.sql', data: 'DROP TABLE users;' })

      expect { described_class.extract_to_directory(zip, target_dir) }
        .to raise_error(described_class::ZipError, /Unsafe entry in ZIP: "link"/)
      expect(files_in(temp_dir)).to be_empty
    end

    it 'enforces the file count limit' do
      stub_const("#{described_class}::MAX_FILES_IN_ZIP", 1)
      zip = raw_zip({ name: 'a.sql', data: 'SELECT 1;' }, { name: 'b.sql', data: 'SELECT 2;' })

      expect { described_class.extract_to_directory(zip, target_dir) }
        .to raise_error(described_class::ZipError, /Too many files/)
      expect(files_in(temp_dir)).to be_empty
    end

    it 'enforces the uncompressed size limit' do
      stub_const("#{described_class}::MAX_UNCOMPRESSED_SIZE", 10)
      zip = raw_zip({ name: 'a.sql', data: 'x' * 6 }, { name: 'b.sql', data: 'x' * 5 })

      expect { described_class.extract_to_directory(zip, target_dir) }
        .to raise_error(described_class::ZipError, /too large/)
      expect(files_in(temp_dir)).to be_empty
    end

    it 'stops inflating an entry that is larger than its declared size' do
      stub_const("#{described_class}::MAX_UNCOMPRESSED_SIZE", 1_000)
      zip = raw_zip(name: 'a.sql', data: 'x' * 5_000, declared_size: 1)

      # Newer versions of rubyzip notice the wrong size before the gem's own limit does
      expect { described_class.extract_to_directory(zip, target_dir) }
        .to raise_error(described_class::ZipError, /too large|damaged/)
      expect(File.size(File.join(target_dir, 'a.sql'))).to be <= 1_000
    end

    it 'reports an entry that does not inflate, and one with other bytes than were stored' do
      [undeflatable_zip, altered_zip].each do |zip|
        expect { described_class.extract_to_directory(zip, target_dir) }
          .to raise_error(described_class::ZipError, /Invalid ZIP archive: a\.sql is damaged/)
      end
    end
  end

  describe '.validate_zip!' do
    let(:zip) { raw_zip(name: 'a.sql', data: 'CREATE TABLE a ();') }

    it 'accepts an archive the gem wrote' do
      archive = described_class.create_from_file_map('05_tables/000001.sql' => 'CREATE TABLE a ();')

      expect { described_class.validate_zip!(archive) }.not_to raise_error
    end

    it 'accepts bytes that Ruby takes for UTF-8, as File.read returns them' do
      expect { described_class.validate_zip!(zip.force_encoding(Encoding::UTF_8)) }.not_to raise_error
    end

    it 'refuses a damaged file, which only shows when it is read' do
      [undeflatable_zip, wrong_header_zip, altered_zip].each do |zip|
        expect { described_class.validate_zip!(zip) }.to raise_error(described_class::ZipError, /a\.sql is damaged/)
      end
    end

    it 'stops reading at the uncompressed size limit' do
      stub_const("#{described_class}::MAX_UNCOMPRESSED_SIZE", 1_000)

      expect { described_class.validate_zip!(raw_zip(name: 'a.sql', data: 'x' * 5_000, declared_size: 1)) }
        .to raise_error(described_class::ZipError, /too large|damaged/)
    end

    it 'counts directories as well' do
      stub_const("#{described_class}::MAX_FILES_IN_ZIP", 2)
      directories = Zip::OutputStream.write_buffer { |archive| %w[a/ b/ c/].each { |name| archive.put_next_entry(name) } }.string

      expect { described_class.validate_zip!(directories) }.to raise_error(described_class::ZipError, /Too many files in ZIP/)
    end

    it 'counts what a directory claims to hold, too' do
      stub_const("#{described_class}::MAX_UNCOMPRESSED_SIZE", 10)

      expect { described_class.validate_zip!(raw_zip(name: 'a/', data: 'x' * 11)) }.to raise_error(described_class::ZipError, /too large/)
    end

    it 'refuses an unsafe entry, so that it is never offered for download' do
      expect { described_class.validate_zip!(raw_zip(name: '../a.sql', data: '')) }
        .to raise_error(described_class::ZipError, /Unsafe entry in ZIP/)
    end

    it 'reports everything that is not a readable archive as one error of the gem' do
      [nil, '', 'fake zip data', zip[0, zip.bytesize - 30], zip[0, zip.bytesize - 5]].each do |unreadable|
        expect { described_class.validate_zip!(unreadable) }
          .to raise_error(BetterStructureSql::Error, /Invalid ZIP archive/)
      end
    end
  end

  describe '.read' do
    it 'returns what the archive was made from, as bytes' do
      files = { '_header.sql' => "SET a.b = 1;\n", '05_tables/é.sql' => 'CREATE TABLE "é" ();' }
      contents = described_class.read(described_class.create_from_file_map(files))

      expect(contents.transform_keys(&:b)).to eq(files.to_h { |name, content| [name.b, content.b] })
    end

    it 'refuses what an extraction refuses' do
      stub_const("#{described_class}::MAX_UNCOMPRESSED_SIZE", 1_000)

      [altered_zip, raw_zip(name: '../a.sql', data: ''), raw_zip(name: 'a.sql', data: 'x' * 5_000, declared_size: 1)].each do |zip|
        expect { described_class.read(zip) }.to raise_error(described_class::ZipError)
      end
    end
  end

  describe '.create_from_file_map' do
    let(:file_map) { { '_header.sql' => 'h', '05_tables/000001.sql' => 't' } }

    it 'writes the same bytes for the same files, in any order and at any time' do
      first = described_class.create_from_file_map(file_map)
      allow(Zip::DOSTime).to receive(:now).and_return(Zip::DOSTime.utc(2042, 1, 2, 3, 4, 6))

      expect(described_class.create_from_file_map(file_map.to_a.reverse.to_h)).to eq(first)
      expect(Zip::File.open_buffer(StringIO.new(first)).map(&:name)).to eq(['05_tables/000001.sql', '_header.sql'])
    end

    it 'refuses more files than an extraction accepts' do
      stub_const("#{described_class}::MAX_FILES_IN_ZIP", 1)

      expect { described_class.create_from_file_map(file_map) }
        .to raise_error(described_class::ZipError, /Too many files for a ZIP archive: 2 \(max 1\)/)
    end
  end
end
