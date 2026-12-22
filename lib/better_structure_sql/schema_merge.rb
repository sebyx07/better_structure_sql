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
      problem = @dumps.filter_map(&:problem).first || different_line_breaks
      return whole_file(problem) if problem

      lists = ThreeWay.new(*@dumps.map(&:entries))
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

    # In a real database all tables have the columns of one side before those of the other
    def merge_tables(changes)
      tables = changes.select { |versions| versions.all? && versions.map(&:text).uniq.size == 3 && versions.first.object.object_type == 'table' }
      merges = tables.to_h { |versions| [versions.first.key, TableMerge.new(*versions.map(&:text), @dialect)] }
      first = merges.each_value.any? { |merge| merge.first_sides == [:theirs] } ? :theirs : :ours
      merges.transform_values { |merge| merge.merged(first) }
    end

    def merge_entry(base, ours, theirs, dispute, table)
      return conflict(ours, theirs, dispute) if dispute
      return ours if ours&.text == theirs&.text || theirs&.text == base&.text
      return theirs if ours&.text == base&.text
      return merge_migrations(base, ours, theirs) if (ours || theirs).object.migrations?

      table ? ours.with(text: table) : conflict(ours, theirs, 'both sides changed it')
    end

    def conflict(ours, theirs, reason)
      entry = ours || theirs
      @conflicts << "#{entry.object.object_type} #{entry.object.name}: #{reason}"
      entry.with(text: Markers.around(ours&.text, theirs&.text))
    end

    # Versions are a set: keep what either side added, drop what either side removed
    def merge_migrations(*versions)
      base, ours, theirs = versions.map { |entry| entry ? entry.text.scan(MIGRATION_VERSION) : [] }
      merged = (ours | theirs) - (base - ours) - (base - theirs)
      template = versions.last(2).compact.first

      template.with(text: template.text.sub(MIGRATION_VERSIONS) { merged.sort.join(",\n") }) if merged.any?
    end

    def whole_file(reason)
      @conflicts << reason
      _base, ours, theirs = @dumps
      ours.with_line_breaks(Markers.around_difference(ours.sql, theirs.sql))
    end
  end
end
