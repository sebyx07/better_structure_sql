# frozen_string_literal: true

require 'tmpdir'
require_relative 'errors'
require_relative 'sql_lexer'
require_relative 'schema_diff/object_key'
require_relative 'schema_diff/line_diff'
require_relative 'schema_diff/definition'
require_relative 'schema_diff/type_change'
require_relative 'schema_diff/risk'
require_relative 'schema_diff/change'
require_relative 'schema_diff/session_block'
require_relative 'schema_diff/trigger_order'

module BetterStructureSql
  # Object-level difference between two schema dumps
  #
  # Statements are matched by the object they are about, not by position: moving one
  # to another file or reordering the dump is not a change. The one order that means
  # something, that of MySQL and SQLite triggers, is compared by {TriggerOrder}.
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
        return full_path.read if full_path.file?

        files = FileWriter.generated_files(full_path)
        raise FileError, "No schema found at #{path}. Dump it first with: rails db:schema:dump_better" if files.empty?

        files.map { |file| full_path.join(file).read }.join("\n\n")
      rescue SystemCallError => e
        raise FileError, "Cannot read the schema at #{path}: #{e.message}"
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
      # @return [Array<String>] Its statements in order; a {SessionBlock} is one
      def statements(sql, dialect)
        statements = SqlLexer.new(sql, dialect:).statements.map(&:text)
        return statements unless dialect == :mysql

        SessionBlock.group(statements, &:itself).map { |block| block.join("\n") }
      end

      # Groups statements by the object they are about
      #
      # @param statements [Array<String>]
      # @param dialect [Symbol]
      # @return [Hash<ObjectKey, String>] SQL of every object
      def objects(statements, dialect)
        statements.group_by { |sql| ObjectKey.of(sql, dialect) }.transform_values { |parts| parts.join("\n\n") }
      end
    end

    # @param old_sql [String] The dump to compare from
    # @param new_sql [String] The dump to compare to
    # @param dialect [Symbol] :postgresql, :mysql or :sqlite
    def initialize(old_sql, new_sql, dialect: :postgresql)
      @old_sql = old_sql
      @new_sql = new_sql
      @dialect = dialect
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

    attr_reader :old_sql, :new_sql, :dialect

    def summary
      actions = changes.map(&:action).tally
      risks = changes.flat_map { |change| change.risks.map(&:label).uniq }.tally
      counts = %i[added changed removed].filter_map { |action| "#{actions[action]} #{action}" if actions[action] }
      warnings = %i[destructive security].filter_map { |label| "#{risks[label]} #{label}" if risks[label] }
      warnings.empty? ? counts.join(', ') : "#{counts.join(', ')} (#{warnings.join(', ')})"
    end

    def find_changes
      return [] if old_sql == new_sql

      old_statements, new_statements = [old_sql, new_sql].map { |sql| self.class.statements(sql, dialect) }
      object_changes(old_statements, new_statements) + TriggerOrder.changes(old_statements, new_statements, dialect)
    end

    # Looks closer only at the statements that one of the dumps does not have: almost none
    def object_changes(old_statements, new_statements)
      # Counted, because a repeated statement differs when the other dump has fewer copies of it
      added = new_statements.tally
      removed = old_statements.reject { |sql| added[sql]&.positive? && (added[sql] -= 1) }
      old_objects, new_objects = [removed, added.flat_map { |sql, count| [sql] * count }].map { |statements| self.class.objects(statements, dialect) }

      (old_objects.keys | new_objects.keys).flat_map do |key|
        old_sql = old_objects[key]
        new_sql = new_objects[key]
        key.migrations? ? migration_changes(old_sql, new_sql) : [Change.between(key, old_sql, new_sql, dialect)]
      end
    end

    # Versions, not the INSERT that lists them all. With the same versions the INSERT itself can differ still:
    # a merge that left its markers or a comma in the list makes a statement that does not load.
    def migration_changes(old_sql, new_sql)
      old_versions, new_versions = [old_sql, new_sql].map { |sql| sql.to_s.scan(/'([^']*)'/).flatten }
      changes = (old_versions - new_versions).map { |version| Change.between(migration(version), "('#{version}')", nil, dialect) } +
                (new_versions - old_versions).map { |version| Change.between(migration(version), nil, "('#{version}')", dialect) }
      return changes if changes.any? || without_versions(old_sql) == without_versions(new_sql)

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
