# frozen_string_literal: true

module BetterStructureSql
  # Turns a database into the ordered sections of a dump
  #
  # {#build} is the one place that decides what a dump contains and in which order:
  # the single-file and the multi-file dump both render the same sections.
  class SectionBuilder
    # @param config [Configuration] Which object types to include
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to read
    # @param adapter [Adapters::BaseAdapter] Adapter of that database
    # @param migrations_per_insert [Integer, nil] Versions per schema_migrations INSERT (nil: all in one)
    def initialize(config, connection, adapter, migrations_per_insert: nil)
      @config = config
      @connection = connection
      @adapter = adapter
      @migrations_per_insert = migrations_per_insert
    end

    # Reads the database and returns its non-empty sections in load order
    #
    # @return [Array<Section>]
    def build
      [
        extensions,
        *type_sections,
        *early_sections,
        sequences,
        tables,
        indexes,
        foreign_keys,
        *relation_dependent_sections,
        triggers,
        comments,
        migrations
      ].compact.reject { |section| section.statements.empty? }
    end

    private

    attr_reader :config, :connection, :adapter

    # SQLite reports its persistent PRAGMAs as extensions
    def extensions
      return unless config.include_extensions

      statements = generate(Generators::ExtensionGenerator, adapter.fetch_extensions(connection))
      Section.new(kind: adapter.dialect == :sqlite ? :pragmas : :extensions, directory: :extensions, statements:)
    end

    def sequences
      return unless config.include_sequences

      Section.new(kind: :sequences, statements: generate(Generators::SequenceGenerator, adapter.fetch_sequences(connection)))
    end

    def tables
      Section.new(kind: :tables, statements: generate(Generators::TableGenerator, ordered_tables), preamble: adapter.tables_preamble)
    end

    def indexes
      Section.new(kind: :indexes, statements: generate(Generators::IndexGenerator, adapter.fetch_indexes(connection), name: :table))
    end

    def foreign_keys
      return if adapter.inline_foreign_keys?

      Section.new(kind: :foreign_keys,
                  statements: generate(Generators::ForeignKeyGenerator, adapter.fetch_foreign_keys(connection), name: :table))
    end

    def triggers
      return unless config.include_triggers

      Section.new(kind: :triggers,
                  statements: generate(Generators::TriggerGenerator, adapter.fetch_triggers(connection), name: :table_name))
    end

    def comments
      return unless config.include_comments && adapter.supports_comments?

      generator = Generators::CommentGenerator.new(config, adapter)
      Section.new(kind: :comments, statements: comment_objects.map do |comment|
        Statement.new(name: comment[:table_name] || comment[:object_name], sql: generator.generate(comment))
      end)
    end

    def comment_objects
      by_type = adapter.fetch_comments(connection)
      columns = by_type.fetch(:columns).map do |(table_name, object_name), comment|
        { object_type: :column, table_name:, object_name:, comment: }
      end
      others = { index: :indexes, view: :views, function: :functions, procedure: :procedures }
      named_comments(:table, by_type.fetch(:tables)) + columns +
        others.flat_map { |object_type, key| named_comments(object_type, by_type.fetch(key)) }
    end

    def named_comments(object_type, comments)
      comments.map { |object_name, comment| { object_type:, object_name:, comment: } }
    end

    # The schema_migrations rows: without them a loaded dump leaves every migration pending
    def migrations
      return unless connection.table_exists?('schema_migrations')

      versions = connection.select_values('SELECT version FROM schema_migrations ORDER BY version')
      batches = @migrations_per_insert ? versions.each_slice(@migrations_per_insert) : [versions].reject(&:empty?)
      statements = batches.map { |batch| Statement.new(name: 'schema_migrations', sql: migrations_insert(batch)) }
      Section.new(kind: :migrations, statements:)
    end

    def migrations_insert(versions)
      insert = adapter.dialect == :mysql ? 'INSERT IGNORE' : 'INSERT'
      suffix = adapter.dialect == :postgresql ? 'ON CONFLICT DO NOTHING;' : ';'
      values = versions.map { |version| "(#{connection.quote(version)})" }.join(",\n")

      "#{insert} INTO #{adapter.quote_identifier('schema_migrations')} (version) VALUES\n#{values}\n#{suffix}"
    end

    # @param generator_class [Class] Generator of the object type
    # @param objects [Array<Hash>] Objects from introspection
    # @param name [Symbol] Key naming the object, or the table it belongs to
    # @return [Array<Statement>]
    def generate(generator_class, objects, name: :name)
      generator = generator_class.new(config, adapter)
      objects.map { |object| Statement.new(name: object[name], sql: generator.generate(object)) }
    end

    # Tables in dump order: by name when sort_tables is set, except that an
    # inheritance child is deferred until right after the last of its parents
    def ordered_tables
      tables = adapter.fetch_tables(connection)
      tables = tables.sort_by { |table| table[:name] } if config.sort_tables
      names = tables.to_set { |table| table[:name] }

      placed = Set.new
      waiting = []
      ordered = []
      place = lambda do |table|
        ordered << table
        placed << table[:name]
        ready, waiting = waiting.partition { |child| parents_placed?(child, names, placed) }
        ready.each(&place)
      end
      tables.each { |table| parents_placed?(table, names, placed) ? place.call(table) : waiting << table }
      ordered + waiting
    end

    def parents_placed?(table, names, placed)
      Array(table[:inherits]).all? { |parent| placed.include?(parent) || names.exclude?(parent) }
    end

    # Custom types that need no routine: created first
    def type_sections
      runs(:types, keyed_types.reject { |key, _| creation_order.needs_function?(key) })
    end

    # Functions that need no relation, together with the custom types that need a
    # routine (a domain CHECK calling a function, a range's canonical function):
    # created before tables, whose defaults, checks and indexes may use them
    def early_sections
      types = keyed_types.select { |key, _| creation_order.needs_function?(key) }
      runs(:functions, types + keyed_functions.reject { |key, _| creation_order.needs_relation?(key) })
    end

    # Views, materialized views and the functions that need a relation, as one
    # sequence in which every object follows the objects it depends on
    def relation_dependent_sections
      functions = keyed_functions.select { |key, _| creation_order.needs_relation?(key) }
      runs(:views, keyed_views + keyed_materialized_views + functions)
    end

    # Sorts objects by dependency and groups neighbours of the same kind into sections
    #
    # @param directory [Symbol] Directory all of them are written to
    # @param keyed [Array<Array(String, Array(Symbol, Statement))>] Dependency key => kind and statement
    # @return [Array<Section>]
    def runs(directory, keyed)
      creation_order.sort(keyed).chunk_while { |(left, _), (right, _)| left == right }.map do |run|
        Section.new(kind: run.first.first, directory:, statements: run.map(&:last))
      end
    end

    # Dependencies between the objects of this database (queried once)
    def creation_order
      @creation_order ||= CreationOrder.for(adapter, connection)
    end

    # Enums, composites, ranges and domains to include, in name order within each kind
    def keyed_types
      @keyed_types ||= begin
        domains, others = adapter.fetch_custom_types(connection).partition { |type| type[:type] == 'domain' }
        keyed(Generators::TypeGenerator, :types, config.include_custom_types ? others : []) { |type| CreationOrder.type_key(type[:name]) } +
          keyed(Generators::TypeGenerator, :domains, config.include_domains ? domains : []) { |type| CreationOrder.type_key(type[:name]) }
      end
    end

    def keyed_functions
      @keyed_functions ||= keyed(Generators::FunctionGenerator, :functions,
                                 config.include_functions ? adapter.fetch_functions(connection) : []) do |function|
        CreationOrder.function_key(function)
      end
    end

    def keyed_views
      keyed(Generators::ViewGenerator, :views, config.include_views ? adapter.fetch_views(connection) : []) do |view|
        CreationOrder.relation_key(view[:name])
      end
    end

    def keyed_materialized_views
      keyed(Generators::MaterializedViewGenerator, :materialized_views,
            config.include_materialized_views ? adapter.fetch_materialized_views(connection) : []) do |view|
        CreationOrder.relation_key(view[:name])
      end
    end

    def keyed(generator_class, kind, objects)
      objects.zip(generate(generator_class, objects)).map { |object, statement| [yield(object), [kind, statement]] }
    end
  end
end
