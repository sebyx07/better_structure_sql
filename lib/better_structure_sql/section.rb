# frozen_string_literal: true

module BetterStructureSql
  # One SQL statement (or a group that belongs together, like a table and its partitions) of a dump
  #
  # name:  the object it creates, or the table it belongs to (indexes, foreign keys, triggers, comments)
  # level: how deep it sits in the dependency order of its directory: it only needs statements of lower levels
  Statement = Data.define(:name, :sql, :level) do
    def initialize(name:, sql:, level: 0) = super
  end

  # A titled run of statements, in load order
  #
  # kind:      what the statements create; picks the title and spacing of the single-file dump
  # directory: FileWriter::SECTION_DIRECTORIES key the statements are written to in a multi-file dump
  # preamble:  SQL written before the title in a single-file dump
  Section = Data.define(:kind, :directory, :statements, :preamble) do
    def initialize(kind:, statements:, directory: kind, preamble: nil) = super

    # Renders the section for a single-file dump
    #
    # @return [String] Preamble, title comment and statements
    def to_sql
      title, separator = self.class::LAYOUT.fetch(kind)
      [preamble, [title, *statements.map(&:sql)].join(separator)].compact.join("\n\n")
    end
  end

  # Kind => title comment and what separates the statements of a single-file dump
  Section::LAYOUT = {
    extensions: ['-- Extensions', "\n"],
    pragmas: ['-- PRAGMAs', "\n"],
    types: ['-- Custom Types', "\n"],
    domains: ['-- Domains', "\n"],
    functions: ['-- Functions', "\n\n"],
    sequences: ['-- Sequences', "\n"],
    tables: ['-- Tables', "\n\n"],
    indexes: ['-- Indexes', "\n"],
    foreign_keys: ['-- Foreign Keys', "\n"],
    views: ['-- Views', "\n\n"],
    materialized_views: ['-- Materialized Views', "\n\n"],
    triggers: ['-- Triggers', "\n\n"],
    comments: ['-- Comments', "\n"],
    migrations: ['-- Schema Migrations', "\n"]
  }.freeze
end
