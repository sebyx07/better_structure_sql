# frozen_string_literal: true

module BetterStructureSql
  # In which stored schema versions one object was added, changed or removed
  #
  # @example
  #   BetterStructureSql::SchemaHistory.new('users').entries.each do |entry|
  #     puts "#{entry.created_at} version #{entry.version_id}: #{entry.change.action}"
  #   end
  class SchemaHistory
    # One change of the object, the stored version it first shows up in, and the one that was compared with
    Entry = Data.define(:version_id, :previous_version_id, :created_at, :change)

    # @param name [String] Object name; a routine without its arguments or an index without its table will do
    # @param object_type [String, nil] "table", "view", "function", ... (nil: whatever has that name)
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] A database of the kind the versions were
    #   dumped from: it only tells their SQL dialect
    # @param versions [ActiveRecord::Relation<SchemaVersion>] Versions to look at, read over the connection of their
    #   model: every one of them is parsed
    def initialize(name, object_type: 'table', connection: BetterStructureSql.connection, versions: SchemaVersion.all)
      @name = name
      @object_type = object_type
      @versions = versions
      @dialect = Adapters::Registry.adapter_for(connection, adapter_override: BetterStructureSql.configuration.adapter).dialect
    end

    # The oldest stored version has no predecessor to compare with: an object it already
    # holds gets no entry there, see {#in_oldest_version?}
    #
    # @return [Array<Entry>] Newest version first
    def entries
      walk unless @entries
      @entries
    end

    # @return [Boolean] Whether the object is older than the stored versions
    def in_oldest_version?
      walk unless @entries
      @in_oldest_version
    end

    # @return [Array<Integer>] Versions left out because their content does not match its hash: what a cut off
    #   one lacks was not removed
    def damaged_version_ids
      walk unless @entries
      @damaged_version_ids
    end

    private

    # Holds two versions at a time
    def walk
      entries = []
      @damaged_version_ids = []
      newer = nil

      versions.each do |id, created_at|
        version = @versions.klass.select(:id, :content, :content_hash).find_by(id:)
        next if version.nil? # deleted by retention meanwhile
        next @damaged_version_ids << id unless version.intact?

        older = { id:, created_at:, dump: SchemaDiff::ParsedDump.new(version.content, @dialect) }
        entries.concat(entries_between(older, newer)) if newer
        newer = older
      end
      # An object of the oldest version is one that an empty dump does not have
      @in_oldest_version = !newer.nil? && changes(SchemaDiff::ParsedDump.new('', @dialect), newer[:dump]).any?
      # Last: after an error half way, the next call starts again
      @entries = entries
    end

    def versions
      @versions.by_format('sql').order(created_at: :desc, id: :desc).pluck(:id, :created_at)
    end

    def entries_between(older, newer)
      changes(older[:dump], newer[:dump]).map do |change|
        Entry.new(version_id: newer[:id], previous_version_id: older[:id], created_at: newer[:created_at], change:)
      end
    end

    # What counts as a change is up to {SchemaDiff}: dumps of several versions of the gem spell the same schema differently
    def changes(old_dump, new_dump)
      SchemaDiff.new(old_dump, new_dump, dialect: @dialect, about: @name).changes.select { |change| wanted?(change) }
    end

    def wanted?(change)
      return false unless @object_type.nil? || change.object_type == @object_type

      object = SchemaDiff::ObjectKey.new(object_type: change.object_type, name: change.name)
      object.named?(@name) || (object.migrations? && @name == 'schema_migrations')
    end
  end
end
