# frozen_string_literal: true

module BetterStructureSql
  # Reports what a dump of this database leaves out, and settings that do not do what they say
  #
  # Severities: an error means a dump or a load fails; a warning that something is missing or stale
  # without anything failing; an info names what is left out on purpose.
  class Doctor
    # severity: one of SEVERITIES
    # message:  what is wrong
    # fix:      what to do about it
    Finding = Data.define(:severity, :message, :fix)

    # Most severe first
    SEVERITIES = %i[error warning info].freeze

    # Types of undumped objects a dump leaves out on purpose: they belong to a server or an account
    # rather than to a schema, or are over
    INTENDED_TYPES = [
      'attached database', 'database setting', 'finished event', 'foreign-data wrapper', 'grants', 'role',
      'security label', 'server', 'subscription', 'tablespace', 'user mapping'
    ].freeze

    # Toggle => introspection of the objects it leaves out when it is false
    HIDING_TOGGLES = {
      include_extensions: %i[fetch_extensions],
      include_custom_types: %i[fetch_custom_types fetch_collations fetch_text_search_objects],
      include_domains: %i[fetch_custom_types],
      include_sequences: %i[fetch_sequences],
      include_functions: %i[fetch_functions],
      include_views: %i[fetch_views],
      include_materialized_views: %i[fetch_materialized_views],
      include_triggers: %i[fetch_triggers],
      include_rules: %i[fetch_rules],
      include_policies: %i[fetch_policies],
      include_events: %i[fetch_events],
      include_comments: %i[fetch_comments]
    }.freeze

    # Command line client Rails loads and dumps SQL schemas with
    LOAD_CLIENTS = { postgresql: 'psql', mysql: 'mysql', sqlite: 'sqlite3' }.freeze
    DUMP_CLIENTS = { postgresql: 'pg_dump', mysql: 'mysqldump', sqlite: 'sqlite3' }.freeze

    # Names listed per finding
    MAX_NAMES = 10

    INITIALIZER = 'config/initializers/better_structure_sql.rb'

    # MySQL's errors for a table and for a column the account may not read
    MYSQL_ACCESS_ERRORS = [1142, 1143].freeze

    private_constant :HIDING_TOGGLES, :LOAD_CLIENTS, :DUMP_CLIENTS, :MAX_NAMES, :INITIALIZER, :MYSQL_ACCESS_ERRORS

    # @param config [Configuration] Configuration the dump is made with
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to check
    def initialize(config = BetterStructureSql.configuration, connection = BetterStructureSql.connection)
      @config = config
      @connection = connection
    end

    # @return [Array<Finding>] Most severe first; empty when everything is fine
    # @raise [ConfigurationError] If a setting is invalid
    def findings
      config.validate!
      found = [
        undumped_objects, hidden_by_toggles, hidden_from_account, unreadable_migrations, unknown_version, cycles,
        output_path, ignored_by_git, renamed_files, default_tasks, *(application if primary?)
      ].flatten.compact
      SEVERITIES.flat_map { |severity| found.select { |finding| finding.severity == severity } }
    end

    private

    attr_reader :config, :connection

    # The checks below return a finding, a list of findings, or nil

    def adapter
      @adapter ||= Adapters::Registry.adapter_for(connection, adapter_override: config.adapter)
    end

    def error(message, fix) = Finding.new(:error, message, fix)

    def warning(message, fix) = Finding.new(:warning, message, fix)

    def info(message, fix) = Finding.new(:info, message, fix)

    def primary? = connection.pool.db_config.primary?

    # What an application has once, whatever the number of its databases
    def application = [left_over_directories, left_over_file, versions_table, web_ui]

    # Checks of the database

    def undumped_objects
      objects = adapter.fetch_undumped_objects(connection)
      objects.group_by { |object| object.values_at(:type, :reason, :error, :fix) }.map do |(type, reason, problem, fix), group|
        message = "Not in the dump: #{type.pluralize(group.size)} #{list(group.pluck(:name))} (#{reason})"
        if problem
          error("#{message}. #{problem}", fix || 'Create it before a dump is loaded')
        elsif INTENDED_TYPES.include?(type)
          info(message, fix || 'Set it up in every environment that needs it')
        else
          warning(message, fix || 'Create it in a step of its own when a database is set up from the dump')
        end
      end
    end

    def hidden_by_toggles
      HIDING_TOGGLES.filter_map do |toggle, fetchers|
        next if config.public_send(toggle)

        objects = fetchers.flat_map { |fetcher| adapter.public_send(fetcher, connection) }
        # Domains are custom types with a toggle of their own
        objects.reject! { |object| object[:type] == 'domain' } if toggle == :include_custom_types
        objects.select! { |object| object[:type] == 'domain' } if toggle == :include_domains
        next if objects.empty?

        names = objects.map { |object| object[:name] || object[:object_name] || object[:table] }
        warning("config.#{toggle} = false leaves out #{list(names.uniq)}", "Remove the setting from #{INITIALIZER}. The dump does not load when something in it needs one of them")
      end
    end

    def hidden_from_account
      adapter.fetch_hidden_kinds(connection).map do |kind, privilege|
        warning("The database hides #{kind} from this account, so a dump misses them without an error",
                "Grant the account #{privilege}, or dump with another account")
      end
    end

    # The one table whose rows a dump reads
    def unreadable_migrations
      return unless connection.table_exists?('schema_migrations')

      # In a savepoint: on PostgreSQL, a query that fails ends the transaction around it
      connection.transaction(requires_new: true) { connection.select_value('SELECT version FROM schema_migrations LIMIT 1') }
      nil
    rescue ActiveRecord::StatementInvalid => e
      raise unless access_denied?(e.cause)

      error('This account may not read schema_migrations, so a dump fails',
            "As the owner of the table: GRANT SELECT ON schema_migrations TO #{account}. Or dump with another account")
    end

    # @param error [Exception, nil] Of the driver: pg, trilogy or mysql2
    def access_denied?(error)
      error.class.name == 'PG::InsufficientPrivilege' || MYSQL_ACCESS_ERRORS.include?(error.try(:error_code) || error.try(:error_number))
    end

    # @return [String] The account of the connection, as GRANT needs it
    def account
      name = connection.select_value('SELECT CURRENT_USER')
      return connection.quote_column_name(name) unless adapter.dialect == :mysql

      user, _at, host = name.rpartition('@')
      "#{connection.quote(user)}@#{connection.quote(host)}"
    end

    def unknown_version
      return unless adapter.database_version == 'unknown'

      warning('The version of the database server is not recognized, so newer features may be missing from the dump',
              'Report it at https://github.com/sebyx07/better_structure_sql/issues with the output of SELECT version()')
    end

    def cycles
      CreationOrder.for(adapter, connection).cycles.map do |keys|
        names = keys.map { |key| key.sub('relation:', 'table or view ').sub(':', ' ') }
        error("These objects need each other, so no order of their statements loads: #{names.join(', ')}",
              'Remove one of the references, for example with a function body the database does not parse (AS $$ ... $$)')
      end
    end

    # Checks of the files

    def full_path = Rails.root.join(config.output_path)

    # The path as people write it
    def output = display(full_path)

    def display(path)
      root = Rails.root.to_s
      path.to_s.delete_prefix("#{root}/")
    end

    def multi_file? = FileWriter.new(config).detect_output_mode(config.output_path) == :multi_file

    def output_path
      if multi_file? ? full_path.file? : full_path.directory?
        kind = multi_file? ? 'a file, but a path without extension names a directory' : 'a directory, but a path with an extension names a file'
        return error("#{output} is #{kind}", 'Change config.output_path, or move it away')
      end

      file = written_directories.find { |directory| !directory.directory? }
      return error("#{display(file)} is a file, but a dump needs a directory there", 'Change config.output_path, or move the file away') if file

      read_only = written_directories.find { |directory| !directory.writable? }
      return error("A dump cannot write to #{display(read_only)}", 'Make the directory writable for this user') if read_only
      return if (multi_file? ? full_path.join(FileWriter::HEADER_FILENAME) : full_path).exist?

      task = config.replace_default_dump ? 'db:schema:dump' : 'db:schema:dump_better'
      task += ":#{connection.pool.db_config.name}" unless primary?
      warning("There is no dump at #{output}", "Run rails #{task}")
    end

    # Directories a dump creates files in, or the closest above that exists: a file can be in the way
    def written_directories
      directories = multi_file? ? [full_path, *section_directories] : [full_path.dirname]
      directories.map { |directory| directory.ascend.find(&:exist?) }
    end

    def section_directories
      FileWriter::SECTION_DIRECTORIES.values.uniq.map { |name| full_path.join(name) }.select(&:exist?)
    end

    def ignored_by_git
      # Files come and go in a directory, so look at one inside
      file = multi_file? ? full_path.join(FileWriter::SECTION_DIRECTORIES[:tables], '000001.sql') : full_path
      git = GitIgnore.new(file)
      rule = git.rule
      return if git.tracked? && !multi_file? # was added with --force

      warning("Git ignores #{output} (#{rule}), so the dump is not committed", 'Remove that rule') if rule
    end

    # Files of a directory that the next dump replaces because config.file_layout changed
    def renamed_files
      return unless multi_file? && SchemaDiff.other_layout?(config.output_path, config.file_layout)

      info("#{output} was not written with config.file_layout = #{config.file_layout.inspect}: the next dump renames its files",
           'Dump once and commit the renamed files on their own')
    end

    # How {FileWriter} recognizes its own files
    def chunk?(file) = file.basename.to_s.match?(FileWriter::CHUNK_FILENAME)

    def generated_object?(file) = file.binread.include?(FileWriter::GENERATED_COMMENT.b)

    # Dumps next to output_path. Only those the gem certainly wrote and nothing uses: the advice is to delete them.
    def left_over_directories
      directories = full_path.dirname.glob("*/#{FileWriter::HEADER_FILENAME}").map(&:dirname).sort
      directories.select { |directory| unused?(directory) && dump?(directory) }.map do |directory|
        warning("#{display(directory)} is a dump that no configured database uses", 'Delete it, if nothing else reads it')
      end
    end

    # Rails' own path. A single file does not tell who wrote it, so do not advise to delete it.
    def left_over_file
      file = Rails.root.join('db/structure.sql')
      return unless dump_replaced? && file.file? && unused?(file)

      warning("#{display(file)} is out of date: with config.replace_default_dump Rails writes #{output}", 'Check whether something still reads it')
    end

    # Whether a directory has a dump in it and nothing else
    def dump?(directory)
      paths = directory.glob('**/*', File::FNM_DOTMATCH).select(&:file?).map { |file| file.relative_path_from(directory).to_s }
      sections, others = paths.partition { |path| path.include?('/') }

      sections.any? && sections.all? { |path| section_file?(directory, path) } &&
        (others - [FileWriter::HEADER_FILENAME, FileWriter::MANIFEST_FILENAME]).empty?
    end

    def section_file?(directory, path)
      file = directory.join(path)
      (FileWriter::SECTION_DIRECTORIES.values | FileWriter::RETIRED_DIRECTORIES).include?(File.dirname(path)) && (chunk?(file) || generated_object?(file))
    end

    # Whether config/database.yml has no database, in any environment, whose schema is at this path
    def unused?(path)
      return false if ENV['SCHEMA'] # moves every schema for one run

      databases = ActiveRecord::Base.configurations.configs_for(include_hidden: true)
      databases = databases.reject(&:primary?) if dump_replaced? # the primary uses output_path instead of Rails' path
      schemas = databases.filter_map { |database| ActiveRecord::Tasks::DatabaseTasks.schema_dump_path(database, :sql) }
      [config.output_path, *schemas].none? { |schema| Rails.root.join(schema).cleanpath == path.cleanpath }
    end

    # Whether Rails dumps the primary database to output_path
    def dump_replaced?
      config.replace_default_dump && schema_format == :sql && !config.output_path.end_with?('.rb')
    end

    # Checks of the Rails integration

    def default_tasks
      replaced = %i[replace_default_dump replace_default_load].select { |option| config.public_send(option) }
      return if replaced.empty?

      options = replaced.map { |option| "config.#{option}" }.join(' and ')
      if config.output_path.end_with?('.rb')
        warning("No effect of #{options}: config.output_path ends in .rb", 'Use a path ending in .sql, or a directory')
      elsif schema_format != :sql
        warning("No effect of #{options}: the Rails schema format of this database is #{schema_format.inspect}",
                'Set schema_format to :sql in config/application.rb, or in config/database.yml if it is set there')
      elsif replaced == [:replace_default_load]
        warning("config.replace_default_dump is off: db:schema:dump writes the output of #{DUMP_CLIENTS.fetch(adapter.dialect)} to #{output}",
                'Set config.replace_default_dump = true')
      elsif replaced == [:replace_default_dump] && !multi_file? # a directory is loaded with SchemaLoader either way
        warning("config.replace_default_load is off: db:schema:load needs the #{LOAD_CLIENTS.fetch(adapter.dialect)} client",
                'Set config.replace_default_load = true')
      end
    end

    # Later Rails versions have a format per database
    def schema_format
      db_config = connection.pool.db_config
      (db_config.respond_to?(:schema_format) ? db_config.schema_format : ActiveRecord.schema_format).to_sym
    end

    def versions_table
      return if !config.enable_schema_versions || connection.table_exists?(SchemaVersion.table_name)

      error("config.enable_schema_versions is on, but the table #{SchemaVersion.table_name} does not exist",
            'Run rails generate better_structure_sql:migration, then rails db:migrate')
    end

    def web_ui
      return if !defined?(Engine) || Engine.authenticator || Engine.authentication_handled_by_routes?
      return if !web_ui_mounted? || access_check_overridden?

      warning('The web UI is mounted without access control: outside development and test it answers 403 to every request',
              "Call BetterStructureSql::Engine.authenticate_with in #{INITIALIZER}")
    end

    def web_ui_mounted?
      app = Rails.application
      app.reload_routes_unless_loaded if app.respond_to?(:reload_routes_unless_loaded) # Rails 8 draws routes on first use
      app.routes.routes.any? { |route| route.app.app == Engine }
    end

    # Applications may redefine the hook of the engine's controller instead
    def access_check_overridden?
      file, = ApplicationController.instance_method(:authenticate_access!).source_location
      file != Engine.root.join('app/controllers/better_structure_sql/application_controller.rb').to_s
    end

    def list(names)
      shown = names.first(MAX_NAMES).join(', ')
      names.size > MAX_NAMES ? "#{shown} and #{names.size - MAX_NAMES} more" : shown
    end

    # Finds the rule that makes git ignore a file, without running git
    class GitIgnore
      Rule = Data.define(:source, :pattern, :base) do
        # @return [Boolean] Whether the rule includes a path again
        def negated? = pattern.start_with?('!')

        # A pattern without a slash, other than a final one, applies at every level below its file
        #
        # @param path [Pathname] Absolute path
        # @param directory [Boolean] Whether the path is a directory
        # @return [Boolean]
        def match?(path, directory:)
          return false if pattern.end_with?('/') && !directory

          glob = pattern.delete_prefix('!').delete_suffix('/')
          glob = glob.include?('/') ? glob.delete_prefix('/') : "**/#{glob}"
          glob = glob.sub(%r{(?<=\A|/)\*\*\z}, '**/*') # Ruby reads a final ** as *
          File.fnmatch?(glob, path.relative_path_from(base).to_s, File::FNM_PATHNAME | File::FNM_DOTMATCH)
        end

        # @return [String] For example ".gitignore:3: *.sql"
        def to_s = "#{source}: #{pattern}"
      end

      # @param file [Pathname] Absolute path, which need not exist
      def initialize(file)
        @file = file
        @root = file.dirname.ascend.find { |directory| directory.join('.git').exist? }
      end

      # @return [Rule, nil] nil when git sees the file, or there is no repository
      def rule
        return unless @root

        # From the top: nothing below an ignored directory can be included again
        paths = @file.ascend.take_while { |path| path != @root }.reverse
        paths.each do |path|
          last = rules_above(path).reverse.find { |rule| rule.match?(path, directory: path != @file) }
          return last if last && !last.negated?
        end
        nil
      end

      # @return [Boolean] Whether the file is in the index: git follows it whatever the rules say
      def tracked?
        return false unless @root && git_directory.join('index').file?

        # An index entry ends with the length of its path in two bytes, the path and a zero byte. Without the
        # length, the file of the same name in another directory would do.
        path = @file.relative_path_from(@root).to_s.b
        git_directory.join('index').binread.include?("#{[path.bytesize].pack('n')}#{path}\0".b)
      end

      private

      # In a worktree or submodule .git is a file that points to the directory
      def git_directory
        dot_git = @root.join('.git')
        dot_git.directory? ? dot_git : @root.join(dot_git.read[/\Agitdir: (.+)$/, 1])
      end

      # Rules that apply to a path, the ones that win last
      def rules_above(path)
        directories = path.dirname.ascend.take_while { |directory| directory != @root } << @root
        rules_in(git_directory.join('info/exclude'), @root) + directories.reverse.flat_map { |directory| rules_in(directory.join('.gitignore'), directory) }
      end

      def rules_in(file, base)
        return [] unless file.file?

        file.readlines(chomp: true).each.with_index(1).filter_map do |line, number|
          pattern = line.sub(/(?<!\\)\s+\z/, '')
          Rule.new(source: "#{file.relative_path_from(@root)}:#{number}", pattern:, base:) unless pattern.empty? || pattern.start_with?('#')
        end
      end
    end
    private_constant :GitIgnore
  end
end
