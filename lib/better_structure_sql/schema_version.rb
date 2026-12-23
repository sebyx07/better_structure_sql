# frozen_string_literal: true

module BetterStructureSql
  # ActiveRecord model for stored schema versions
  #
  # Stores schema snapshots with metadata for versioning, comparison,
  # and restoration. Supports both single-file and multi-file formats
  # with optional ZIP archive storage.
  class SchemaVersion < ActiveRecord::Base
    # Text in UTF-8, as every dump is written and hashed: a connection with encoding: latin1 returns it in that one,
    # a PostgreSQL database with SQL_ASCII as bytes
    class Utf8Text < ActiveRecord::Type::Text
      # @param value [String, nil] What the database returned
      # @return [String, nil]
      def deserialize(value)
        text = super
        text&.encoding == Encoding::BINARY ? text.dup.force_encoding(Encoding::UTF_8) : text&.encode(Encoding::UTF_8)
      end
    end

    self.table_name = 'better_structure_sql_schema_versions'

    attribute :content, Utf8Text.new

    # Callbacks
    before_save :set_metadata

    # Validations
    validates :content, presence: true
    validates :content_hash, presence: true,
                             format: { with: /\A[a-f0-9]{32}\z/,
                                       message: 'must be 32-character MD5 hex digest' }
    validates :pg_version, presence: true
    validates :format_type, presence: true, inclusion: { in: %w[sql rb] }
    validates :output_mode, presence: true, inclusion: { in: %w[single_file multi_file] }

    # Scopes
    # Ties on created_at (second-precision columns) resolve to the most recently inserted row
    scope :latest_first, -> { order(created_at: :desc, id: :desc) }
    scope :by_format, ->(type) { where(format_type: type) }
    scope :by_output_mode, ->(mode) { where(output_mode: mode) }
    scope :recent, ->(limit) { latest_first.limit(limit) }
    scope :oldest_first, -> { order(created_at: :asc, id: :asc) }

    # Class method to get latest version
    def self.latest
      latest_first.first
    end

    # Instance methods
    def size
      # Use stored content_size if available and content hasn't changed
      if content_size.present? && !content_changed?
        content_size
      else
        content.bytesize
      end
    end

    # Returns human-readable size string
    #
    # @return [String] Formatted size (e.g., "1.5 MB", "250 KB")
    def formatted_size
      bytes = size
      if bytes < 1024
        "#{bytes} bytes"
      elsif bytes < 1024 * 1024
        "#{(bytes / 1024.0).round(2)} KB"
      else
        "#{(bytes / 1024.0 / 1024.0).round(2)} MB"
      end
    end

    # Checks if this version uses multi-file format
    #
    # @return [Boolean] True if multi-file format
    def multi_file?
      output_mode == 'multi_file'
    end

    # Checks if this version has a ZIP archive
    #
    # @return [Boolean] True if ZIP archive exists
    def zip_archive?
      zip_archive.present?
    end

    # Compares this version's hash with another hash
    #
    # @param other_hash [String] Hash to compare against
    # @return [Boolean] True if hashes match
    def hash_matches?(other_hash)
      content_hash == other_hash
    end

    # Compares the content with its hash: MySQL without strict mode cut a schema larger than its column
    #
    # @return [Boolean] True if the content is what was stored
    def intact?
      hash_matches?(Digest::MD5.hexdigest(content))
    end

    # Extracts ZIP archive to target directory
    #
    # @param target_dir [String, Pathname] Target directory path
    # @return [String, nil] Target directory path or nil if no archive
    def extract_zip_to_directory(target_dir)
      return nil unless zip_archive?

      ZipGenerator.extract_to_directory(zip_archive, target_dir)
      target_dir
    end

    private

    # The only place that computes size and line count: values given for them are overwritten
    def set_metadata
      return unless content_changed?

      self.content_size = content.bytesize
      # A last line without a newline counts too
      self.line_count = content.count("\n") + (content.end_with?("\n") ? 0 : 1)
    end
  end
end
