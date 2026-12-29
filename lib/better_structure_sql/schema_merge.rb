# frozen_string_literal: true

require 'active_support'
require 'active_support/core_ext/enumerable'
require_relative 'schema_merge/disputes'
require_relative 'schema_merge/dump'
require_relative 'schema_merge/manifest'
require_relative 'schema_merge/markers'
require_relative 'schema_merge/table_merge'
require_relative 'schema_merge/three_way'

module BetterStructureSql
  # Merges two versions of a schema dump object by object
  #
  # A line merge conflicts whenever two branches touch neighbouring lines, and in a
  # schema file they nearly always do: both append a migration version, both add a
  # table or a column. Here every statement is an object with a name, so only changes
  # that have to do with each other conflict.
  # exe/better_structure_sql uses it as a git merge driver, without loading Rails.
  #
  # A merge without a conflict is the dump of a database that ran both changes. A wrong one
  # is worse than none: whatever is not understood is a conflict. {ThreeWay} orders the
  # statements, {TableMerge} merges a table, {Disputes} finds changes that do not go together.
  class SchemaMerge
    MIGRATION_VERSION = /\('(?:[^']|'')*'\)/
    MIGRATION_VERSIONS = /#{MIGRATION_VERSION}(?:,\s*#{MIGRATION_VERSION})*/
    # The first of several, as dumps before 1.0 have them
    MIGRATIONS_INSERT = /\A.*?#{MIGRATION_VERSIONS}[^;]*;/m

    # The list of versions in a schema directory
    DIRECTORY_MIGRATIONS = %r{(?:\A|/)20_migrations/[^/]+\z}

    # Merges a file of a dump: SQL, or the manifest
    #
    # @param path [String] Name of the file in the repository. The header next to its directory tells the database
    # @return [SchemaMerge, Manifest]
    def self.for(path, base, ours, theirs)
      return Manifest.new(base, ours, theirs) if File.basename(path) == '_manifest.json'

      header = File.join(File.dirname(path, 2), '_header.sql')
      new(base, ours, theirs, path:, header: (File.read(header, encoding: 'UTF-8') if File.file?(header)))
    end

    # @param base [String] Dump both sides started from, empty when both added the file
    # @param ours [String] Dump of the current branch
    # @param theirs [String] Dump of the branch being merged
    # @param path [String] Name of the file
    # @param header [String, nil] The dump's _header.sql, when the file is one of a directory
    def initialize(base, ours, theirs, path: 'structure.sql', header: nil)
      @conflicts = []
      @path = path
      @dialect = Dump.dialect_of(header, [ours, theirs, base])
      @dumps = [base, ours, theirs].map { |sql| Dump.new(sql, dialect: @dialect, path:) }
      @sql = merge
    end

    # @return [Array<String>] What is in conflict, and why
    attr_reader :conflicts

    # @return [String] The merged dump; what is in conflict stands between git's conflict markers
    def to_s = @sql

    private

    def merge
      problem = @dumps.filter_map(&:problem).first || different_line_breaks || lost_migrations || directory_migrations
      return whole_file(problem) if problem

      base = @dumps.first
      lists = ThreeWay.new(*@dumps.map { |dump| base.inline_keys? && !dump.inline_keys? ? dump.entries_in_order_of(base) : dump.entries })
      order = lists.order or return whole_file('the order of the statements changed on both sides')

      disputes = Disputes.new(lists, order, @dialect).to_h
      tables = merge_tables(order.reject { |key| disputes.key?(key) }.map { |key| lists.versions(key) })
      entries = order.filter_map { |key| merge_entry(*lists.versions(key), disputes[key], tables[key]) }
      @dumps[1].render(entries, other: @dumps[2])
    end

    # Those in a string or a function are a part of the schema, and nobody can tell which ones are meant
    def different_line_breaks
      _base, ours, theirs = @dumps
      'only one side has the line breaks of Windows' if ours.windows? != theirs.windows? && ours.sql != theirs.sql
    end

    # The list stands at the end of a dump. Without it everything before may be cut off as well, at the end of a statement
    def lost_migrations
      base, *sides = @dumps.map(&:migrations?)
      'only one side has the list of migrations: the dump of the other one may be cut off' if base && sides.uniq.many?
    end

    # A branch that was dumped by a version before 1.0 again. The merged dump keeps the form of the other one
    def older_dump?
      base, *sides = @dumps.map(&:inline_keys?)
      base && !sides.all?
    end

    # In a directory the driver sees one file at a time, and only those that both sides changed. A dropped table comes
    # back when the other side moved it to the next file, and a new index stays when its column is gone. Nothing shows
    # that but this list, which is usually in conflict without a driver as well
    def directory_migrations
      return unless @path.match?(DIRECTORY_MIGRATIONS)

      base, *sides = @dumps.map { |dump| dump.sql.scan(MIGRATION_VERSION).sort }
      return if sides.uniq.one? || sides.include?(base)

      'both sides ran migrations, and git may have merged other files of this directory wrongly. Take either side, migrate and dump again'
    end

    # In a real database all tables have the columns of one side before those of the other
    def merge_tables(changes)
      tables = changes.select { |versions| versions.all? && versions.map(&:text).uniq.size == 3 && versions.first.object.object_type == 'table' }
      merges = tables.to_h { |versions| [versions.first.key, TableMerge.new(*versions.map(&:text), @dialect)] }
      first = merges.each_value.any? { |merge| merge.first_sides == [:theirs] } ? :theirs : :ours
      merges.transform_values { |merge| merge.merged(first) }
    end

    def merge_entry(base, ours, theirs, dispute, table)
      return conflict(ours, theirs, dispute) if dispute
      return ours || theirs if base && Dump::KEY_SETTINGS.include?(base.object) && older_dump?
      return ours if ours&.text == theirs&.text || theirs&.text == base&.text
      return theirs if ours&.text == base&.text
      return merge_migrations(base, ours, theirs) if (ours || theirs).object.migrations?

      table ? ours.with(text: table) : conflict(ours, theirs, 'both sides changed it')
    end

    def conflict(ours, theirs, reason)
      entry = ours || theirs
      @conflicts << "#{entry.object.object_type} #{entry.object.name}: #{reason}"
      entry.with(text: [ours&.text, theirs&.text])
    end

    # Versions are a set: keep what either side added, drop what either side removed. In the order of time, like a dump
    def merge_migrations(*versions)
      base, ours, theirs = versions.map { |entry| entry ? entry.text.scan(MIGRATION_VERSION) : [] }
      merged = (ours | theirs) - (base - ours) - (base - theirs)
      template = versions.last(2).compact.first

      template.with(text: template.text[MIGRATIONS_INSERT].sub(MIGRATION_VERSIONS) { merged.sort.join(",\n") }) if merged.any?
    end

    def whole_file(reason)
      @conflicts << reason
      _base, ours, theirs = @dumps
      ours.with_line_breaks(Markers.around_difference(ours.sql, theirs.sql))
    end
  end
end
