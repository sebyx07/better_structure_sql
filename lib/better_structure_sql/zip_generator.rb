# frozen_string_literal: true

require 'active_support/core_ext/numeric/bytes'
require 'fileutils'
require 'pathname'
require 'zip'
require 'stringio'

module BetterStructureSql
  # Writes and extracts the ZIP archives of multi-file schema dumps
  #
  # The number of files, their names and their declared sizes are checked before the first file is written.
  class ZipGenerator
    # The most a ZIP counts without its Zip64 extension (65,535 announces that extension).
    # Past it rubyzip writes archives without complaint that it cannot read back in full:
    # version 2 drops the entries beyond 65,535, version 3 fails on exactly 65,535.
    MAX_FILES_IN_ZIP = 65_534
    MAX_UNCOMPRESSED_SIZE = 800.megabytes
    EXTRACT_CHUNK_SIZE = 1.megabyte

    # First moment the format can express. Not the current time, so the same files give the same bytes.
    ENTRY_TIME = Zip::DOSTime.utc(1980, 1, 1)

    # Far longer than any name the gem writes, and short enough for every file system
    MAX_NAME_BYTES = 1_024

    # Empty, ".", "..", with a separator of Windows or a null byte, or longer than file systems accept
    UNSAFE_SEGMENT = /\A\.{0,2}\z|[\\\0]|.{256}/mn

    # Raised for an archive that is unreadable, unsafe or over the limits
    class ZipError < Error; end

    class << self
      # Create ZIP from file map (path => content hash)
      # @param file_map [Hash<String, String>] Hash of relative paths to content
      # @return [String] ZIP file binary data
      # @raise [ZipError] if there are more files than an archive can hold
      def create_from_file_map(file_map)
        if file_map.size > MAX_FILES_IN_ZIP
          raise ZipError, "Too many files for a ZIP archive: #{file_map.size} (max #{MAX_FILES_IN_ZIP}). " \
                          'Dump into fewer files: config.file_layout = :chunked, or a higher config.max_lines_per_file'
        end

        buffer = Zip::OutputStream.write_buffer do |zip|
          file_map.sort.each do |name, content|
            entry = Zip::Entry.new('', name)
            entry.time = ENTRY_TIME
            zip.put_next_entry(entry)
            zip.write(content)
          end
        end
        buffer.string
      end

      # Read an archive into memory
      # @param zip_binary [String] ZIP file binary data
      # @return [Hash<String, String>] Contents of the files by their paths, as binary strings
      # @raise [ZipError] if the ZIP is unreadable, exceeds the safety limits or contains an unsafe entry
      def read(zip_binary)
        remaining_bytes = MAX_UNCOMPRESSED_SIZE
        safe_entries(zip_binary).to_h do |entry|
          content = ''.b
          remaining_bytes -= inflate(entry, remaining_bytes) { |chunk| content << chunk }
          [entry.name, content]
        end
      end

      # Extract ZIP to directory
      # @param zip_binary [String] ZIP file binary data
      # @param target_dir [String, Pathname] Target directory path
      # @raise [ZipError] if the ZIP is unreadable, exceeds the safety limits or contains an unsafe entry
      def extract_to_directory(zip_binary, target_dir)
        entries = safe_entries(zip_binary)
        FileUtils.mkdir_p(target_dir)
        remaining_bytes = MAX_UNCOMPRESSED_SIZE

        entries.each do |entry|
          path = File.join(target_dir, entry.name)
          FileUtils.mkdir_p(File.dirname(path))
          File.open(path, 'wb') do |file|
            remaining_bytes -= inflate(entry, remaining_bytes) { |chunk| file.write(chunk) }
          end
        end
      end

      # Validate that an archive can be extracted: safe names, within the limits, every file undamaged
      # @param zip_binary [String] ZIP file binary data
      # @raise [ZipError] if the ZIP is unreadable, exceeds the safety limits or contains an unsafe entry
      def validate_zip!(zip_binary)
        remaining_bytes = MAX_UNCOMPRESSED_SIZE
        safe_entries(zip_binary).each { |entry| remaining_bytes -= inflate(entry, remaining_bytes) }
        nil
      end

      private

      # @return [Array<Zip::Entry>] The files of an archive that passed every check
      def safe_entries(zip_binary)
        entries = open_zip(zip_binary)
        raise ZipError, "Too many files in ZIP (max #{MAX_FILES_IN_ZIP})" if entries.size > MAX_FILES_IN_ZIP

        raise_too_large if entries.sum(&:size) > MAX_UNCOMPRESSED_SIZE

        entries = entries.reject(&:directory?)
        unsafe = entries.find { |entry| entry.symlink? || !plain_relative_path?(entry.name) } || file_used_as_directory(entries)
        raise ZipError, "Unsafe entry in ZIP: #{unsafe.name.inspect}" if unsafe

        entries
      end

      def open_zip(zip_binary)
        raise ZipError, 'Invalid ZIP archive: it is empty' if zip_binary.to_s.empty?

        begin
          # As bytes: in a string that Ruby takes for UTF-8, rubyzip would count characters
          Zip::File.open_buffer(StringIO.new(zip_binary.b)).entries
        rescue StandardError => e
          # A truncated archive fails with whatever rubyzip's parser trips over, NoMethodError included
          raise ZipError, "Invalid ZIP archive: #{e.message}"
        end
      end

      # Only names such as the gem writes them: that leaves no way out of the target directory
      def plain_relative_path?(name)
        return false unless name.bytesize.between?(1, MAX_NAME_BYTES)

        name.b.split('/', -1).none? { |segment| segment.match?(UNSAFE_SEGMENT) }
      end

      # @return [Zip::Entry, nil] "a" in an archive that also holds "a/b.sql"
      def file_used_as_directory(entries)
        directories = entries.map { |entry| File.dirname(entry.name.b) }.uniq
        directories = directories.flat_map { |directory| Pathname(directory).descend.map(&:to_s) }.to_set
        entries.find { |entry| directories.include?(entry.name.b) }
      end

      # Read one entry, trusting the bytes actually decompressed rather than the declared size
      # @yieldparam chunk [String] The next bytes of the file
      # @return [Integer] Size of the file
      # @raise [ZipError] if the entry is damaged or inflates past the remaining byte budget
      def inflate(entry, remaining_bytes)
        size = checksum = 0
        stream = open_entry(entry)

        while (chunk = stream.read(EXTRACT_CHUNK_SIZE))
          size += chunk.bytesize
          raise_too_large if size > remaining_bytes

          checksum = Zlib.crc32(chunk, checksum)
          yield chunk if block_given?
        end
        # rubyzip does not compare it
        raise_damaged(entry, 'wrong checksum') if checksum != entry.crc

        size
      rescue Zip::Error, Zlib::Error => e
        raise_damaged(entry, e.message)
      end

      def open_entry(entry)
        entry.get_input_stream
      rescue StandardError => e
        # Parses the header in front of the file: see {#open_zip}
        raise_damaged(entry, e.message)
      end

      def raise_damaged(entry, reason)
        raise ZipError, "Invalid ZIP archive: #{entry.name} is damaged (#{reason})"
      end

      def raise_too_large
        raise ZipError, "ZIP content too large (max #{MAX_UNCOMPRESSED_SIZE} bytes)"
      end
    end
  end
end
