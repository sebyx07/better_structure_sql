# frozen_string_literal: true

require_relative '../tasks'

module BetterStructureSql
  class SchemaDiff
    # The work behind db:schema:verify, db:schema:diff and db:schema:history
    #
    # Each method returns the lines the task prints and its exit status, which means what it
    # does for diff(1): 0 no difference, 1 differences. When it cannot compare it says why on
    # stderr and exits 2: a scheduled run must not take a network failure for a changed schema.
    module Tasks
      # Names the database itself where a stored version is expected
      CURRENT = 'current'

      class << self
        # Compares the schema on disk with the database, writing neither
        #
        # @param name [String, nil] Database of an application that has several; nil: the primary one
        # @return [Array(Array<String>, Integer)] Lines and exit status
        def verify(name = nil)
          BetterStructureSql::Tasks.attempt('verify the schema') do
            next compare_with_dump(BetterStructureSql.configuration, BetterStructureSql.connection, 'db:schema:dump_better') unless name

            BetterStructureSql::Tasks.with_database(name) do |config, connection|
              compare_with_dump(config, connection, "db:schema:dump_better:#{name}")
            end
          end
        end

        # Compares two stored versions, or a stored version with the database
        #
        # @param from [String, nil] Version ID or "current"; nil: the two latest SQL versions
        # @param to [String, nil] Version ID or "current"; nil: the database
        # @return [Array(Array<String>, Integer)] Lines and exit status
        def diff(from = nil, to = nil)
          BetterStructureSql::Tasks.attempt('compare schemas') do
            raise SchemaVersionError, "Name the version to compare from too: rails \"db:schema:diff[FROM,#{to}]\"" if from.blank? && to.present?

            from, to = latest_two if from.blank?
            (old_label, old_sql), (new_label, new_sql) = [from, to.presence || CURRENT].map { |id| labelled_sql(id) }

            report(SchemaDiff.new(old_sql, new_sql, dialect:), old_label, new_label)
          end
        end

        # Lists the stored versions in which an object changed
        #
        # @param name [String, nil] Object name
        # @param object_type [String, nil] "table", "view", ...; nil: whatever has that name
        # @return [Array(Array<String>, Integer)] Lines, and 0
        def history(name, object_type = nil)
          BetterStructureSql::Tasks.attempt('read the schema history') do
            raise SchemaVersionError, 'Name an object: rails "db:schema:history[users]"' if name.blank?

            check_versions_table
            history = SchemaHistory.new(name, object_type: object_type.presence)
            known = history.in_oldest_version?
            raise SchemaVersionError, "Not found in any stored version: #{[object_type.presence, name].compact.join(' ')}" if history.entries.empty? && !known

            lines = history.entries.flat_map { |entry| ["version #{entry.version_id}, #{time(entry.created_at)}", entry.change.to_s, ''] }
            lines << "#{name} is already in the oldest stored version" if known
            lines.concat(history.damaged_version_ids.map { |id| "Left out version #{id}, which is damaged: its content does not match its hash" })
            [lines, 0]
          end
        end

        private

        def compare_with_dump(config, connection, dump_task)
          path = display(config.output_path)
          raise ConfigurationError, "#{path} is a Ruby schema; only SQL schemas can be verified" if path.end_with?('.rb')

          diff = SchemaDiff.new(SchemaDiff.read(path), SchemaDiff.dump(connection, config:), dialect: dialect(connection, config))
          lines, status = report(diff, path, 'the database')
          [[*lines, *other_layout(path, config, dump_task), *not_compared(path), *(remedy(path, dump_task) unless diff.empty?)], status]
        end

        def other_layout(path, config, dump_task)
          return [] unless SchemaDiff.other_layout?(path, config.file_layout)

          ['', "#{path} was not written with config.file_layout = #{config.file_layout.inspect}. Dump again, which renames its files: rails #{dump_task}"]
        end

        def not_compared(path)
          files = SchemaDiff.hand_written_files(path)
          return [] if files.empty?

          ['', 'Not compared, because no dump wrote them (rails db:schema:load runs them all the same):', *files.map { |file| "  #{File.join(path, file)}" }]
        end

        # The same text on every machine, for a path below the application's root
        def display(path)
          root = Rails.root.to_s
          path.delete_prefix("#{root}/")
        end

        def report(diff, old_label, new_label)
          [["--- #{old_label}", "+++ #{new_label}", '', diff.to_s], diff.empty? ? 0 : 1]
        end

        def remedy(path, dump_task)
          [
            '',
            "#{path} does not match the database.",
            "  The database is right: rails #{dump_task}, then commit #{path}",
            "  #{path} is right: the database is behind, run its migrations (rails db:migrate)"
          ]
        end

        def dialect(connection = BetterStructureSql.connection, config = BetterStructureSql.configuration)
          Adapters::Registry.adapter_for(connection, adapter_override: config.adapter).dialect
        end

        def latest_two
          check_versions_table
          ids = SchemaVersion.by_format('sql').recent(2).pluck(:id)
          return ids.reverse if ids.size == 2

          raise SchemaVersionError, "Needs two stored SQL versions, found #{ids.size}. Store one with: rails db:schema:store" if ids.empty?

          raise SchemaVersionError, "Needs two stored SQL versions, found only #{ids.first}. Compare it with the database: rails \"db:schema:diff[#{ids.first}]\""
        end

        # @return [Array(String, String)] What the version is called in the output, and its SQL
        def labelled_sql(id)
          return ['the database', SchemaDiff.dump] if id == CURRENT

          check_versions_table
          # A database would take "12abc" for 12
          version = SchemaVersion.select(:id, :created_at, :format_type, :content).find_by(id:) if id.to_s.match?(/\A\d+\z/)
          raise SchemaVersionError, "Version #{id} not found. List the stored versions with: rails db:schema:versions" unless version
          raise SchemaVersionError, "Version #{id} is a Ruby schema; only SQL schemas can be compared" unless version.format_type == 'sql'

          ["version #{version.id}, #{time(version.created_at)}", version.content]
        end

        def check_versions_table
          # The first one raises when there is no database, the second one for a table of version 0.1.0
          return if SchemaVersion.table_exists? && SchemaVersions.table_exists?

          raise SchemaVersionError, "This database has no schema versions table. Create it with:\n  " \
                                    "rails generate better_structure_sql:migration\n  rails db:migrate"
        end

        def time(created_at)
          created_at.strftime('%Y-%m-%d %H:%M:%S')
        end
      end
    end
  end
end
