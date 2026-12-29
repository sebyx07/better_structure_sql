# frozen_string_literal: true

require 'tmpdir'
require_relative 'errors'
require_relative 'sql_lexer'
require_relative 'adapters/query_log_tags'
require_relative 'schema_diff/object_key'
require_relative 'schema_diff/line_breaks'
require_relative 'schema_diff/line_diff'
require_relative 'schema_diff/definition'
require_relative 'schema_diff/type_change'
require_relative 'schema_diff/serial_columns'
require_relative 'schema_diff/inline_keys'
require_relative 'schema_diff/risk'
require_relative 'schema_diff/change'
require_relative 'schema_diff/session_block'
require_relative 'schema_diff/trigger_order'
require_relative 'schema_diff/key_order'
require_relative 'schema_diff/parsed_dump'

module BetterStructureSql
  # Object-level difference between two schema dumps
  #
  # Statements are matched by the object they are about, not by position: moving one
  # to another file or reordering the dump is not a change. Where an order means something,
  # {TriggerOrder} and {KeyOrder} compare it.
  #
  # @example
  #   diff = BetterStructureSql::SchemaDiff.new(old_sql, new_sql, dialect: :postgresql)
  #   diff.changes.each { |change| puts change.action, change.object_type, change.name }
  #   puts diff
  class SchemaDiff
    # The versions in a schema_migrations INSERT, as a dump lists them
    VERSION_LIST = /\('[^']*'\)(?:,\s*\('[^']*'\))*/
    private_constant :VERSION_LIST

    class << self
      # Reads the SQL of a dump on disk, without the hand-written files of a directory: no dump contains what they do
      #
      # @param path [String, Pathname] Schema file or directory, relative to Rails.root
      # @return [String]
      # @raise [FileError] If there is no schema at that path, or it cannot be read
      def read(path)
        full_path = Rails.root.join(path)
        return read_file(full_path, path) if full_path.file?

        files = FileWriter.generated_files(full_path)
        raise FileError, "No schema found at #{path}. Dump it first with: rails db:schema:dump_better" if files.empty?

        contents = files.map { |file| read_file(full_path.join(file), file) }.reject(&:empty?)
        contents.join(contents.all? { |sql| LineBreaks.windows?(sql) } ? "\r\n\r\n" : "\n\n")
      rescue SystemCallError, EncodingError => e
        raise FileError, "Cannot read the schema at #{path}: #{e.message}"
      end

      # The files of a schema directory that {.read} leaves out, and a load runs
      #
      # @param path [String, Pathname] Schema file or directory, relative to Rails.root
      # @return [Array<String>] Paths relative to the directory, in load order; none for a single file
      def hand_written_files(path)
        full_path = Rails.root.join(path)
        full_path.directory? ? SchemaLoader.sql_files(full_path) - FileWriter.generated_files(full_path) : []
      end

      # @param path [String, Pathname] Schema file or directory, relative to Rails.root
      # @param file_layout [Symbol] config.file_layout
      # @return [Boolean] Whether a dump would give other names to some files of the directory. The schema is the same
      def other_layout?(path, file_layout)
        full_path = Rails.root.join(path)
        return false unless full_path.directory?

        # The versions of the migrations are named alike in every layout
        files = FileWriter.generated_files(full_path) - [FileWriter::HEADER_FILENAME]
        files.reject! { |file| File.dirname(file) == FileWriter::SECTION_DIRECTORIES[:migrations] }
        files.any? { |file| File.basename(file).match?(FileWriter::CHUNK_FILENAME) != (file_layout == :chunked) }
      end

      # Dumps a database as the configuration says, without touching the schema on disk
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to dump
      # @param config [Configuration]
      # @return [String] SQL of the dump
      def dump(connection = BetterStructureSql.connection, config: BetterStructureSql.configuration)
        Dir.mktmpdir('better_structure_sql') do |directory|
          temporary = config.dup
          temporary.output_path = File.join(directory, File.basename(config.output_path))
          Dumper.new(temporary, connection).dump(store_version: false)
          read(temporary.output_path)
        end
      end

      # @param sql [String] A dump
      # @param dialect [Symbol]
      # @return [Array<String>] Its statements in order; a {SessionBlock} is one, and so is a key in a table ({InlineKeys})
      def statements(sql, dialect)
        statements = SqlLexer.new(sql, dialect:).statements.map(&:text)
        return statements if dialect == :postgresql

        statements = statements.map { |statement| without_query_log_tags(statement) }
        return statements if dialect == :sqlite

        SessionBlock.group(statements, &:itself).flat_map { |block| InlineKeys.take_out(block.join("\n")) }
      end

      # Groups statements by the object they are about
      #
      # @param statements [Array<String>]
      # @param dialect [Symbol]
      # @param keys [Hash<String, ObjectKey>] The objects of statements that are known already: naming one is the slow part
      # @return [Hash<ObjectKey, String>] SQL of every object
      def objects(statements, dialect, keys: {})
        statements.group_by { |sql| keys[sql] ||= ObjectKey.of(sql, dialect) }.transform_values { |parts| parts.join("\n\n") }
      end

      private

      # Rails adds them to every statement, in new applications in development only. Dumps before 1.0 have those that
      # SQLite and MySQL store: at the end of a statement, and in a table behind an added column
      def without_query_log_tags(statement)
        return statement unless statement.include?('*/')

        statement.gsub(%r{ (/\*(?:(?!\*/).)*\*/)(?=[,);]|\z)}m) { |comment| Adapters::QueryLogTags.tags?(Regexp.last_match(1)) ? '' : comment }
      end

      def read_file(file, name)
        sql = file.read(encoding: 'UTF-8')
        raise EncodingError, "#{name} is not valid UTF-8" unless sql.valid_encoding?

        sql
      end
    end

    # @param old_sql [String, ParsedDump] The dump to compare from
    # @param new_sql [String, ParsedDump] The dump to compare to
    # @param dialect [Symbol] :postgresql, :mysql or :sqlite
    # @param about [String, nil] Name of an object: only what mentions it is compared, which is faster
    def initialize(old_sql, new_sql, dialect: :postgresql, about: nil)
      @old_dump, @new_dump = [old_sql, new_sql].map { |dump| dump.is_a?(ParsedDump) ? dump : ParsedDump.new(dump, dialect) }
      @dialect = dialect
      @about = about
    end

    # @return [Array<Change>] Sorted by object type, then name
    def changes
      @changes ||= find_changes.sort_by { |change| [change.object_type, change.name, change.new_sql || change.old_sql] }
    end

    # @return [Boolean] Whether both dumps describe the same schema
    def empty?
      changes.none?
    end

    # @return [String] Summary line, then every change with its risks and line diff
    def to_s
      return 'No schema changes' if empty?

      ["Schema changes: #{summary}", *changes].join("\n\n")
    end

    private

    attr_reader :old_dump, :new_dump, :dialect, :about

    def summary
      actions = changes.map(&:action).tally
      risks = changes.flat_map { |change| change.risks.map(&:label).uniq }.tally
      counts = %i[added changed removed].filter_map { |action| "#{actions[action]} #{action}" if actions[action] }
      warnings = %i[destructive security].filter_map { |label| "#{risks[label]} #{label}" if risks[label] }
      warnings.empty? ? counts.join(', ') : "#{counts.join(', ')} (#{warnings.join(', ')})"
    end

    def find_changes
      return [] if old_dump.sql == new_dump.sql

      statements = statements_to_compare
      changes = object_changes(*statements) + TriggerOrder.changes(*statements, dialect)
      return changes unless dialect == :mysql

      changes.reject { |change| needless_setting?(change) } + KeyOrder.changes(old_dump, new_dump, *statements)
    end

    # @return [Array(Array<String>, Array<String>)] Of the old and the new dump
    def statements_to_compare
      unix = old_dump.windows? || new_dump.windows?
      dumps = [old_dump, new_dump].map { |dump| dump.statements(unix:) }
      dumps = SerialColumns.spell_alike(*dumps, asked_for: about && ObjectKey.unquoted(about)) if dialect == :postgresql
      # Naming the object of every statement is the slow part, and few of them hold the first word of the
      # name. In any case: "table users" is the name of a comment, COMMENT ON TABLE "users" its statement.
      word = about.to_s[/[[:word:]]+/]
      word ? dumps.map { |statements| statements.grep(/#{word}/i) } : dumps
    end

    # A dump without foreign keys in its tables, as all before 1.0 are, loads the same without the settings for them
    def needless_setting?(change)
      return false unless change.object_type == 'setting' && InlineKeys::SETTINGS.include?(change.name)

      (change.old_sql.nil? && !InlineKeys.foreign_keys?(old_dump.sql)) || (change.new_sql.nil? && !InlineKeys.foreign_keys?(new_dump.sql))
    end

    # An object is all of its statements, in their order: of two that set the same thing, the last one counts
    def object_changes(old_statements, new_statements)
      keys = {}
      old_objects, new_objects = [old_statements, new_statements].map { |statements| self.class.objects(statements, dialect, keys:) }

      (old_objects.keys | new_objects.keys).flat_map do |key|
        old_sql = old_objects[key]
        new_sql = new_objects[key]
        next [] if old_sql == new_sql

        key.migrations? ? migration_changes(old_sql, new_sql) : [Change.between(key, old_sql, new_sql, dialect)]
      end
    end

    # Versions, not the INSERT that lists them all. With the same versions the INSERT itself can differ still:
    # a merge that left its markers or a comma in the list makes a statement that does not load, one that listed
    # a version twice makes a file that no dump writes.
    def migration_changes(old_sql, new_sql)
      old_versions, new_versions = [old_sql, new_sql].map { |sql| sql.to_s.scan(/'([^']*)'/).flatten }
      changes = (old_versions - new_versions).map { |version| Change.between(migration(version), "('#{version}')", nil, dialect) } +
                (new_versions - old_versions).map { |version| Change.between(migration(version), nil, "('#{version}')", dialect) }
      return changes if changes.any? || (old_versions.tally == new_versions.tally && without_versions(old_sql) == without_versions(new_sql))

      [Change.between(migration('schema_migrations'), old_sql, new_sql, dialect)]
    end

    # Once each: how many INSERTs share the versions depends on the layout of the dump
    def without_versions(sql)
      sql.to_s.gsub(VERSION_LIST, '').split(/(?<=;)\s*/).uniq
    end

    def migration(version)
      ObjectKey.new(object_type: ObjectKey::MIGRATIONS, name: version)
    end
  end
end
