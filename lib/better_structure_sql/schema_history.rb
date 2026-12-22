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
      @oldest_objects.any?
    end

    # @return [Array<Integer>] Versions left out because their content does not match its hash: what a cut off
    #   one lacks was not removed
    def damaged_version_ids
      walk unless @entries
      @damaged_version_ids
    end

    private

    # Holds the content of one version at a time, and the SQL of the object in two
    def walk
      entries = []
      @damaged_version_ids = []
      newer = nil

      versions.each do |id, created_at|
        version = @versions.klass.select(:id, :content, :content_hash).find_by(id:)
        next if version.nil? # deleted by retention meanwhile
        next @damaged_version_ids << id unless version.intact?

        older = { id:, created_at:, objects: objects_in(version.content) }
        entries.concat(entries_between(older, newer)) if newer
        newer = older
      end
      @oldest_objects = newer ? newer[:objects] : {}
      # Last: after an error half way, the next call starts again
      @entries = entries
    end

    def versions
      @versions.by_format('sql').order(created_at: :desc, id: :desc).pluck(:id, :created_at)
    end

    def objects_in(content)
      SchemaDiff.objects(mentioning_name(SchemaDiff.statements(content, @dialect)), @dialect).select { |key, _| wanted?(key) }
    end

    # Naming the object of every statement is the slow part, and few of them hold the first word of the
    # name. In any case: "table users" is the name of a comment, COMMENT ON TABLE "users" its statement.
    def mentioning_name(statements)
      word = @name[/[[:word:]]+/]
      word ? statements.grep(/#{word}/i) : statements
    end

    def wanted?(key)
      (@object_type.nil? || key.object_type == @object_type) && key.named?(@name)
    end

    def entries_between(older, newer)
      keys = (older[:objects].keys | newer[:objects].keys).sort_by { |key| [key.object_type, key.name] }
      keys.filter_map do |key|
        old_sql = older[:objects][key]
        new_sql = newer[:objects][key]
        next if old_sql == new_sql

        change = SchemaDiff::Change.between(key, old_sql, new_sql, @dialect)
        Entry.new(version_id: newer[:id], previous_version_id: older[:id], created_at: newer[:created_at], change:)
      end
    end
  end
end
