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
    def initialize(config, connection, adapter)
      @config = config
      @connection = connection
      @adapter = adapter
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
        *table_sections,
        *index_sections,
        foreign_keys,
        *late_sections,
        triggers,
        rules,
        comments,
        policies,
        events,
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

    def foreign_keys
      return if adapter.inline_foreign_keys?

      Section.new(kind: :foreign_keys,
                  statements: generate(Generators::ForeignKeyGenerator, adapter.fetch_foreign_keys(connection), name: :table))
    end

    def triggers
      return unless config.include_triggers

      Section.new(kind: :triggers,
                  statements: generate(Generators::TriggerGenerator, on_dumped_relations(adapter.fetch_triggers(connection), :table_name), name: :table_name))
    end

    def rules
      return unless config.include_rules

      Section.new(kind: :rules, directory: :triggers,
                  statements: generate(Generators::RuleGenerator, on_dumped_relations(adapter.fetch_rules(connection), :table), name: :table))
    end

    # Triggers and rules can belong to a view. When a toggle leaves that out, they would not load
    #
    # @param relation [Symbol] Key naming the table or view
    def on_dumped_relations(objects, relation)
      return objects if config.include_views || objects.empty?

      views = adapter.fetch_views(connection).to_set { |view| view[:name] }
      objects.reject { |object| views.include?(object[relation]) }
    end

    def policies
      return unless config.include_policies

      Section.new(kind: :policies, statements: generate(Generators::PolicyGenerator, adapter.fetch_policies(connection), name: :table))
    end

    def events
      return unless config.include_events

      Section.new(kind: :events, statements: generate(Generators::EventGenerator, adapter.fetch_events(connection)))
    end

    def comments
      return unless config.include_comments && adapter.supports_comments?

      generator = Generators::CommentGenerator.new(config, adapter)
      Section.new(kind: :comments, statements: dumped_comments.map do |comment|
        Statement.new(name: comment[:parent] || comment[:object_name], sql: generator.generate(comment))
      end)
    end

    # A comment on an object a toggle leaves out would not load
    def dumped_comments
      included = {
        type: config.include_custom_types, domain: config.include_domains, sequence: config.include_sequences,
        view: config.include_views, materialized_view: config.include_materialized_views, trigger: config.include_triggers,
        function: config.include_functions, procedure: config.include_functions, aggregate: config.include_functions
      }
      adapter.fetch_comments(connection).reject do |comment|
        included.values_at(comment[:object_type], comment[:parent_type]).include?(false)
      end
    end

    # The schema_migrations rows: without them a loaded dump leaves every migration pending
    #
    # In the order of time, two branches with a migration each usually conflict at its end. That is wanted: git can merge
    # the rest of a dump into another schema, and nothing else would show it (spec/integration/branch_merge_spec.rb).
    # Not when a branch has merged main and lives on: its version then stands in the middle. Only a check that runs the
    # migrations finds a wrong merge there (docs/guides/drift-check.md).
    def migrations
      return unless connection.table_exists?('schema_migrations')

      versions = connection.select_values('SELECT version FROM schema_migrations').sort
      Section.new(kind: :migrations, statements: versions.empty? ? [] : [Statement.new(name: 'schema_migrations', sql: migrations_insert(versions))])
    end

    def migrations_insert(versions)
      insert = adapter.dialect == :mysql ? 'INSERT IGNORE' : 'INSERT'
      suffix = adapter.dialect == :postgresql ? 'ON CONFLICT DO NOTHING;' : ';'
      values = versions.map { |version| "(#{connection.quote(version)})" }.join(",\n")

      "#{insert} INTO #{adapter.quote_identifier('schema_migrations')} (version) VALUES\n#{values}\n#{suffix}"
    end

    # @param generator_class [Class] Generator of the object type
    # @param objects [Array<Hash>] Objects from introspection, with a :level when the adapter orders them itself
    # @param name [Symbol] Key naming the object, or the table it belongs to
    # @return [Array<Statement>]
    def generate(generator_class, objects, name: :name)
      generator = generator_class.new(config, adapter)
      objects.map { |object| Statement.new(name: object[name], sql: generator.generate(object), level: object.fetch(:level, 0)) }
    end

    # Collations, text search objects and the custom types that need neither a function nor a relation
    def type_sections
      sections(:types, collations + text_search_objects + types.reject { |type| needs_function?(type) || needs_relation?(type) })
    end

    # Functions that need no relation, together with the custom types that need a
    # function (a domain CHECK calling it, a range's canonical function): created
    # before tables, whose defaults, checks and indexes may use them
    def early_sections
      sections(:functions, (types.select { |type| needs_function?(type) } + functions).reject { |entry| needs_relation?(entry) })
    end

    def table_sections
      sections = sections(:tables, with_needed(tables))
      first = sections.index { |section| section.kind == :tables }
      sections[first] = sections[first].with(preamble: adapter.tables_preamble) if first
      sections
    end

    def index_sections
      sections(:indexes, with_needed(indexes + statistics + table_settings))
    end

    # Views, materialized views and what needs a relation, unless a table or an index needed it first
    def late_sections
      sections(:views, late)
    end

    # Views and materialized views, each kind in its own order first, then the functions and types that need a relation
    def late
      @late ||= creation_order.sort(views) + creation_order.sort(materialized_views) +
                (functions + types).select { |entry| needs_relation?(entry) }
    end

    # Adds what the given entries need out of {#late}, and removes it there
    #
    # Rare: a column default calling a function that reads another table, a column of a table's row type.
    def with_needed(entries)
      needed = creation_order.needed_by(entries.map(&:key))
      taken, @late = late.partition { |entry| needed.include?(entry.key) }
      entries + taken
    end

    # Sorts entries by dependency and groups neighbours of the same kind into sections
    #
    # @param directory [Symbol] Directory all of them are written to
    # @param entries [Array<CreationOrder::Entry>]
    # @return [Array<Section>]
    def sections(directory, entries)
      warn_about_cycles(entries)

      creation_order.with_levels(entries).chunk { |entry, _level| entry.kind }.map do |kind, run|
        statements = run.map { |entry, level| entry.statement.level == level ? entry.statement : entry.statement.with(level:) }
        Section.new(kind:, directory:, statements:)
      end
    end

    # A dump with a cycle in it is complete, but does not load: say so while the database is at hand
    def warn_about_cycles(entries)
      creation_order.cycles_among(entries).each do |cycle|
        Rails.logger&.warn("Circular dependency, the dump cannot be loaded in any order of these objects: #{cycle.join(', ')}")
      end
    end

    # Dependencies between the objects of this database (queried once)
    def creation_order
      @creation_order ||= CreationOrder.for(adapter, connection)
    end

    def needs_relation?(entry) = creation_order.needs_relation?(entry.key)

    def needs_function?(entry) = creation_order.needs_function?(entry.key)

    def collations
      entries(:collations, Generators::CollationGenerator, config.include_custom_types ? adapter.fetch_collations(connection) : []) do |collation|
        CreationOrder.collation_key(collation[:name])
      end
    end

    # A thesaurus names another dictionary in its options, which no catalog records as a dependency
    def text_search_objects
      objects = config.include_custom_types ? adapter.fetch_text_search_objects(connection) : []
      thesauri, others = objects.partition { |object| object[:template]&.last == 'thesaurus' }
      dictionaries = others.select { |object| object[:type] == 'dictionary' }.map { |object| CreationOrder.text_search_key(object) }

      entries(:text_search, Generators::TextSearchGenerator, objects) do |object|
        [CreationOrder.text_search_key(object), *(dictionaries if thesauri.include?(object))]
      end
    end

    # Enums, composites, ranges and domains to include, in name order within each kind, then the defaults and checks that cannot come with their domain
    def types
      @types ||= begin
        domains, others = adapter.fetch_custom_types(connection).partition { |type| type[:type] == 'domain' }
        domains, parts = DetachedParts.split_domains(config.include_domains ? domains : [], creation_order)
        { types: config.include_custom_types ? others : [], domains: }.flat_map do |kind, objects|
          entries(kind, Generators::TypeGenerator, objects) { |type| CreationOrder.type_key(type[:name]) }
        end + entries(:domains, Generators::TypeGenerator, parts) do |domain|
          domain[:default] ? CreationOrder.domain_default_key(domain[:name]) : CreationOrder.check_key(domain[:name], domain[:constraints].sole[:name])
        end
      end
    end

    def functions
      @functions ||= entries(:functions, Generators::FunctionGenerator, config.include_functions ? adapter.fetch_functions(connection) : []) do |function|
        CreationOrder.function_key(function)
      end
    end

    # The tables, then the defaults and constraints that cannot be part of them
    def tables
      tables = ordered_tables
      parts = []
      if creation_order.detached_parts?
        detached = DetachedParts.new(tables, creation_order)
        tables = detached.remaining_tables
        parts = detached.parts
      end

      entries(:tables, Generators::TableGenerator, tables) { |table| CreationOrder.relation_key(table[:name]) } +
        entries(:tables, Generators::TablePartGenerator, parts, name: :owner) { |part| [part[:key], *part[:needs]] }
    end

    # Tables in dump order: by name, except that an inheritance child waits until right after the last of its parents
    def ordered_tables
      tables = adapter.fetch_tables(connection).sort_by { |table| table[:name] }

      resolver = DependencyResolver.new
      tables.each { |table| resolver.add_object(table[:name], depends_on: table[:inherits]) }
      by_name = tables.index_by { |table| table[:name] }
      resolver.resolve_by_waiting.map { |name| by_name.fetch(name) }
    end

    def indexes
      entries(:indexes, Generators::IndexGenerator, adapter.inline_indexes? ? [] : adapter.fetch_indexes(connection), name: :table) do |index|
        CreationOrder.index_key(index[:name])
      end
    end

    def statistics
      entries(:statistics, Generators::StatisticsGenerator, adapter.fetch_statistics(connection), name: :table) do |object|
        CreationOrder.statistics_key(object[:name])
      end
    end

    # Replica identities and CLUSTER ON may name an index; constraints are nodes of the adapter's dependencies
    def table_settings
      entries(:table_settings, Generators::TableSettingGenerator, adapter.fetch_table_settings(connection), name: :table) do |setting|
        next CreationOrder.check_key(setting[:table], setting[:constraint][:name]) if setting[:constraint]

        index = setting[:index] || setting[:cluster_index]
        ["table_settings:#{setting[:table]}", *(CreationOrder.index_key(index) if index)]
      end
    end

    # The views, then the column defaults that cannot come with them
    def views
      views, defaults = DetachedParts.split_views(config.include_views ? adapter.fetch_views(connection) : [], creation_order)

      entries(:views, Generators::ViewGenerator, views) { |view| CreationOrder.relation_key(view[:name]) } +
        entries(:views, Generators::ViewGenerator, defaults) { |view| CreationOrder.default_key(view[:name], view[:column_defaults].sole[:column]) }
    end

    # The materialized views, then what cannot come with them
    def materialized_views
      views, indexes, statistics, settings =
        DetachedParts.split_materialized_views(config.include_materialized_views ? adapter.fetch_materialized_views(connection) : [], creation_order)

      entries(:materialized_views, Generators::MaterializedViewGenerator, views) { |view| CreationOrder.relation_key(view[:name]) } +
        entries(:indexes, Generators::IndexGenerator, indexes, name: :table) { |index| CreationOrder.view_index_key(index[:name]) } +
        entries(:statistics, Generators::StatisticsGenerator, statistics, name: :table) { |object| CreationOrder.view_statistics_key(object[:name]) } +
        entries(:table_settings, Generators::TableSettingGenerator, settings, name: :table) do |setting|
          ["table_settings:#{setting[:table]}", CreationOrder.view_index_key(setting[:cluster_index])]
        end
    end

    # Statements whose place depends on other objects
    #
    # @yieldparam object [Hash] Object from introspection
    # @yieldreturn [String, Array<String>] Its CreationOrder key, then the keys it needs besides those the adapter reports
    # @return [Array<CreationOrder::Entry>]
    def entries(kind, generator_class, objects, name: :name)
      generate(generator_class, objects, name:).each_with_index.map do |statement, index|
        key, *needs = yield(objects[index])
        CreationOrder::Entry.new(key:, kind:, statement:, needs:)
      end
    end
  end
end
