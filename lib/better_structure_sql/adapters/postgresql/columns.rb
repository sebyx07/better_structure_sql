# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Table columns: types, defaults, identity, generation expressions, collations, storage settings
      module Columns
        # Rewrites format_type output into the short type names used in dumps
        TYPE_ALIASES = [
          [/\Acharacter varying/, 'varchar'],
          [/\Acharacter(?=\(|\[|\z)/, 'char'],
          [/\Atimestamp(\(\d+\))? without time zone/, 'timestamp\1'],
          [/\Atimestamp(\(\d+\))? with time zone/, 'timestamptz\1'],
          [/\Atime(\(\d+\))? without time zone/, 'time\1']
        ].freeze

        # Version stamp the server itself writes into attoptions of every column. It is not a
        # setting and differs between databases; pg_dump leaves it out as well.
        SERVER_STAMP_OPTION = 'pg_attver'

        # What CREATE TABLE says about a column; the other keys of a column are read to decide what else to dump
        COLUMN_KEYS = %i[name type default nullable not_null collation generated identity serial].freeze

        # What a partition takes from its parent and may override
        INHERITED_KEYS = %i[name default nullable generated storage compression].freeze

        private_constant :COLUMN_KEYS, :INHERITED_KEYS

        private

        # Batch fetch all columns for multiple tables
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Table oids
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of column hashes
        def fetch_all_columns(connection, oids)
          query = <<~SQL.squish
            SELECT
              a.attrelid AS table_oid,
              c.relname AS table_name,
              a.attname AS column_name,
              format_type(a.atttypid, a.atttypmod) AS data_type,
              pg_get_expr(ad.adbin, ad.adrelid) AS expression,
              NOT a.attnotnull AS nullable,
              a.attidentity AS identity,
              a.attgenerated AS generated,
              a.attislocal AS local,
              CASE WHEN a.attcollation <> t.typcollation THEN a.attcollation::regcollation::text END AS collation,
              #{storage_name('a.attstorage')} AS storage,
              #{storage_name('t.typstorage')} AS type_storage,
              CASE a.attcompression WHEN 'p' THEN 'pglz' WHEN 'l' THEN 'lz4' END AS compression,
              NULLIF(a.attstattarget, -1) AS statistics,
              #{options_list('a.attoptions', except: SERVER_STAMP_OPTION)} AS options,
              sc.relname AS sequence_name,
              seq.seqtypid::regtype::text AS sequence_type,
              CASE WHEN sc.relpersistence <> c.relpersistence THEN CASE sc.relpersistence WHEN 'u' THEN 'UNLOGGED' ELSE 'LOGGED' END END
                AS sequence_persistence,
              seq.seqstart, seq.seqincrement, seq.seqmin, seq.seqmax, seq.seqcache, seq.seqcycle
            FROM pg_attribute a
            JOIN pg_class c ON c.oid = a.attrelid
            JOIN pg_type t ON t.oid = a.atttypid
            LEFT JOIN pg_attrdef ad ON ad.adrelid = a.attrelid AND ad.adnum = a.attnum
            LEFT JOIN pg_depend dep ON dep.refobjid = a.attrelid AND dep.refobjsubid = a.attnum
              AND dep.classid = 'pg_class'::regclass AND dep.deptype = 'i' AND a.attidentity <> ''
            LEFT JOIN pg_sequence seq ON seq.seqrelid = dep.objid
            LEFT JOIN pg_class sc ON sc.oid = seq.seqrelid
            WHERE a.attrelid IN (#{oid_list(oids)})
              AND a.attnum > 0
              AND NOT a.attisdropped
            ORDER BY a.attrelid, a.attnum
          SQL

          result = Hash.new { |hash, key| hash[key] = [] }
          connection.select_all(query).each do |row|
            result[row['table_oid']] << build_column(row)
          end
          result
        end

        # SQL naming a storage code the way ALTER COLUMN ... SET STORAGE does
        #
        # @param column [String] Column holding the code
        # @return [String] SQL expression
        def storage_name(column)
          "CASE #{column} WHEN 'p' THEN 'PLAIN' WHEN 'e' THEN 'EXTERNAL' WHEN 'm' THEN 'MAIN' ELSE 'EXTENDED' END"
        end

        # SQL rendering an options array (reloptions, attoptions) as "name=value, ..."
        #
        # @param column [String] Column holding the options
        # @param prefix [String] Written before every name
        # @param except [String, nil] Option to leave out
        # @return [String] SQL expression, NULL when there are no options
        def options_list(column, prefix: '', except: nil)
          <<~SQL.squish
            (
              SELECT string_agg('#{prefix}' || o.option_name || '=' || CASE WHEN o.option_value ~ '^[A-Za-z0-9_.]+$'
                                                                       THEN o.option_value ELSE quote_literal(o.option_value) END, ', ')
              FROM pg_options_to_table(#{column}) o
              #{"WHERE o.option_name <> '#{except}'" if except}
            )
          SQL
        end

        # Build a column hash from a column row
        #
        # @param row [Hash] Row from fetch_all_columns
        # @return [Hash] Column metadata
        def build_column(row)
          generated = row['generated'].presence
          expression = stable_sql(row['expression']) { %(column "#{row['table_name']}"."#{row['column_name']}") }
          {
            table: row['table_name'],
            name: row['column_name'],
            type: normalize_type(row['data_type']),
            default: generated ? nil : expression,
            nullable: row['nullable'],
            collation: row['collation'],
            generated: generated && { expression:, kind: generated == 's' ? 'STORED' : 'VIRTUAL' },
            # The identity of a partition is its parent's: only the parent's column has a sequence
            identity: row['seqstart'] && build_identity(row),
            local: row['local'],
            storage: row['storage'],
            type_storage: row['type_storage'],
            compression: row['compression'],
            statistics: row['statistics'],
            options: row['options']
          }
        end

        # Build identity column metadata
        #
        # @param row [Hash] Row from fetch_all_columns
        # @return [Hash] Identity metadata with :generation and sequence options, and :sequence_name
        #   when the sequence does not have the name PostgreSQL generates. What an identity clause cannot say is in
        #   :altered_sequence, with its :name: the options of a sequence that has another type than its column, with
        #   that :data_type, and the :persistence of one that is logged when its table is not, or the other way around
        def build_identity(row)
          identity = { generation: row['identity'] == 'a' ? 'ALWAYS' : 'BY DEFAULT' }
          name = row['sequence_name']
          identity[:sequence_name] = name if name && name != generated_name(row['table_name'], row['column_name'], 'seq')

          options = { start_value: row['seqstart'], increment: row['seqincrement'], min_value: row['seqmin'],
                      max_value: row['seqmax'], cache_size: row['seqcache'], cycle: row['seqcycle'] }
          altered = {}
          # PostgreSQL 14 has no unlogged sequences: there, the one of an unlogged table is logged
          altered[:persistence] = row['sequence_persistence'] if row['sequence_persistence'] && version_at_least?(database_version, '15')
          if row['sequence_type'] == row['data_type']
            identity.merge!(options)
          else
            altered.merge!(data_type: row['sequence_type'], **options)
          end
          altered.any? ? identity.merge(altered_sequence: { name:, **altered }) : identity
        end

        # Name the :serial type of the columns that create their sequence. They keep their :type and :default
        #
        # @param columns [Hash<Integer, Array<Hash>>] Columns by table oid
        # @param sequences [Hash<Integer, Array<Hash>>] Owned sequences by table oid
        def mark_serial_columns(columns, sequences)
          sequences.each do |oid, owned|
            owned.select { |sequence| sequence[:serial] }.each do |sequence|
              columns[oid].find { |column| column[:name] == sequence[:column] }[:serial] = sequence[:serial]
            end
          end
        end

        # Point each column at its valid not-null constraint, which PostgreSQL has from version 18 on
        #
        # A column whose constraint is NOT VALID becomes nullable: the constraint is added after the table.
        #
        # @param columns [Hash<Integer, Array<Hash>>] Columns by table oid
        # @param constraints [Hash<Integer, Array<Hash>>] Constraints by table oid
        # @param parents [Hash<Integer, Array<Hash>>] Parents by table oid
        def link_not_null_constraints(columns, constraints, parents)
          holders = constraints.flat_map { |oid, list| list.map { |constraint| [constraint[:name], oid] } }
                               .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }

          constraints.each do |oid, list|
            by_name = columns[oid].index_by { |column| column[:name] }
            list.select { |constraint| constraint[:type] == :not_null }.each do |constraint|
              column = by_name.fetch(constraint[:columns].first)
              constraint[:generated] = constraint[:name] == generated_name(column[:table], column[:name], 'not_null') &&
                                       holders[constraint[:name]].all? { |holder| holder == oid || descends_from?(holder, oid, parents) }
              column.merge!(constraint[:validated] ? { not_null_constraint: constraint } : { nullable: true })
            end
          end
        end

        # PostgreSQL generates a constraint name that is free in the whole schema. Another table can have it:
        # LIKE copies names, and long ones are shortened to the same text. Only the copies that partitions and
        # children inherit do not count, because they are created later.
        def descends_from?(oid, ancestor, parents)
          Array(parents[oid]).any? { |parent| parent[:oid] == ancestor || descends_from?(parent[:oid], ancestor, parents) }
        end

        # Put the columns of inheritance children where INHERITS puts them: those of the parents first, in their order
        #
        # A child that got a parent, or whose parent got a column, when it already existed has another order. No
        # statement restores that one, so the dump of a loaded database would list the columns differently.
        #
        # @param columns [Hash<Integer, Array<Hash>>] Columns by table oid
        # @param parents [Hash<Integer, Array<Hash>>] Parents by oid of the inheritance child
        # @param oids [Array<Integer>] The children to look at
        # @param ordered [Set<Integer>] The children that are done
        def order_inherited_columns(columns, parents, oids = parents.keys, ordered = Set.new)
          oids.each do |oid|
            from = parents.fetch(oid, []).pluck(:oid)
            next if from.empty? || !ordered.add?(oid)

            order_inherited_columns(columns, parents, from, ordered)
            position = columns.values_at(*from).flatten.pluck(:name).uniq.each_with_index.to_h
            columns[oid] = columns[oid].sort_by.with_index { |column, index| [position.fetch(column[:name], position.size), index] }
          end
        end

        # What the parents of an inheritance child give each of its columns
        #
        # @param parents [Array<Array<Hash>>] Columns of each parent
        # @return [Hash<String, Hash>] Column name => inherited column, with an :expression of nil when they disagree about it
        def inherited_columns(parents)
          parents.flatten.group_by { |column| column[:name] }.transform_values do |definitions|
            generated = definitions.filter_map { |column| column[:generated] }.uniq
            definitions.first.merge(
              generated: generated.many? ? { expression: nil } : generated.first,
              default: definitions.filter_map { |column| column[:default] }.first,
              compression: definitions.filter_map { |column| column[:compression] }.first,
              nullable: definitions.all? { |column| column[:nullable] || column.dig(:not_null_constraint, :no_inherit) }
            )
          end
        end

        # Whether PARTITION OF recreates the columns of a partition
        #
        # Not-null constraints (PostgreSQL 18+) then have the name of the parent's. That loses a name
        # only when one of the two was chosen: a partition attached later has generated names of its own.
        # Under a primary key that only the partition has, they get a generated name: a chosen one is lost.
        #
        # @param columns [Array<Hash>] Columns of the partition
        # @param parent_columns [Array<Hash>] Columns of its parent
        # @param own_key [Array<String>] Columns of the primary key that the parent does not have
        # @return [Boolean]
        def same_columns_as_parent?(columns, parent_columns, own_key)
          columns.map { |column| column.slice(*INHERITED_KEYS) } == parent_columns.map { |column| column.slice(*INHERITED_KEYS) } &&
            columns.zip(parent_columns).none? do |column, parent|
              names = [column, parent].map { |side| side.dig(:not_null_constraint, :name) }
              chosen = [column, parent].map { |side| !side.dig(:not_null_constraint, :generated) }
              column[:identity] || (names.uniq.many? && chosen.any?) || (names.last && chosen.last && own_key.include?(column[:name]))
            end
        end

        # Columns as CREATE TABLE lists them; INHERITS recreates those a child does not define itself
        #
        # @param columns [Array<Hash>] Columns from fetch_all_columns
        # @param inherited [Hash<String, Hash>] What the parents of an inheritance child define
        # @param partition [Symbol, nil] :of, :attached or nil
        # @return [Array<Hash>] Column metadata
        def listed_columns(columns, inherited, partition)
          columns = columns.reject { |column| column[:local] == false } unless partition
          columns.map do |column|
            not_null = custom_not_null(column, partition)
            # PostgreSQL 15 and older reject an expression that is inherited, even when it is the same
            repeated = column[:generated] && inherited.dig(column[:name], :generated) && !version_at_least?(database_version, '16')
            listed = column.slice(*COLUMN_KEYS)
            listed[:not_null] = not_null if not_null
            listed[:generated] = nil if repeated
            listed
          end
        end

        # What NOT NULL alone does not say about the not-null constraint of a column
        #
        # @return [Hash, nil] :name unless PostgreSQL generates it, :no_inherit, and :inherited when
        #   INHERITS brings the constraint: NOT NULL would add another one
        def custom_not_null(column, partition)
          constraint = column[:not_null_constraint]
          return unless constraint
          return { inherited: true } if constraint[:inherited] && !constraint[:local] && !partition

          { name: (constraint[:name] unless constraint[:generated]), no_inherit: constraint[:no_inherit] || nil }.compact.presence
        end

        # Settings CREATE TABLE does not give the columns, for ALTER TABLE ... ALTER COLUMN
        #
        # @param columns [Array<Hash>] Columns from fetch_all_columns
        # @param inherited [Hash<String, Hash>] What the parents of an inheritance child define
        # @param partition [Symbol, nil] :of, :attached or nil
        # @return [Array<Hash>] :column and its settings to change with their new values
        def column_settings(columns, inherited, partition)
          columns.filter_map do |column|
            # A partition created with PARTITION OF has the storage and compression of its parent
            changes = partition == :of ? {} : storage_changes(column, inherited[column[:name]])
            changes = overrides(column, inherited[column[:name]]).merge(changes) if inherited.key?(column[:name])
            changes[:statistics] = column[:statistics] if column[:statistics]
            changes[:options] = column[:options] if column[:options]
            { column: column[:name], **changes } if changes.any?
          end
        end

        def storage_changes(column, inherited)
          inherited ||= { storage: column[:type_storage] }
          changes = {}
          changes[:storage] = column[:storage] if column[:storage] != inherited[:storage]
          changes[:compression] = column[:compression] || 'default' if column[:compression] != inherited[:compression]
          changes
        end

        # What an inheritance child changes about a column it inherits
        #
        # A column the child lists as well (:local) says it all in CREATE TABLE, except what it does not have:
        # a default, or the NOT NULL that PostgreSQL 17 and older let a child drop.
        #
        # @raise [IntrospectionError] If a parent generates the column and the child does not
        def overrides(column, inherited)
          if inherited[:generated] && !column[:generated]
            raise IntrospectionError, "Column \"#{column[:table]}\".\"#{column[:name]}\" is not generated, but the column it inherits is. " \
                                      'No statement creates such a table. Replace the column of the parent with an ordinary one, or drop it there'
          end

          changes = {}
          changes[:default] = column[:default] if column[:default] != inherited[:default] && (column[:default].nil? || !column[:local])
          changes[:expression] = column[:generated][:expression] if !column[:local] && column[:generated] != inherited[:generated]
          changes[:nullable] = column[:nullable] if overrides_nullable?(column, inherited)
          changes[:identity] = column[:identity] if !column[:local] && column[:identity]
          changes
        end

        def overrides_nullable?(column, inherited)
          return column[:nullable] && !inherited[:nullable] if column[:local]

          constraint = column[:not_null_constraint]
          return column[:nullable] != inherited[:nullable] unless constraint

          constraint[:local] && !named_not_null(column, inherited)
        end

        # Not-null constraint of a column an inheritance child does not list, when SET NOT NULL
        # would not recreate it: it has another name than the one it would get, or is NO INHERIT
        #
        # @param column [Hash] Column from fetch_all_columns
        # @param inherited [Hash, nil] The column as the parents define it
        # @return [Hash, nil] Constraint
        def named_not_null(column, inherited)
          constraint = column[:not_null_constraint]
          return if constraint.nil? || inherited.nil? || column[:local] || !constraint[:local]

          recreated = constraint[:inherited] ? constraint[:name] == inherited.dig(:not_null_constraint, :name) : constraint[:generated]
          constraint if constraint[:no_inherit] || !recreated
        end

        # Shorten format_type output to the type names used in dumps
        #
        # @param type [String] format_type output (e.g. "character varying(255)[]")
        # @return [String] Normalized type (e.g. "varchar(255)[]")
        def normalize_type(type)
          # A database has thousands of columns and a few dozen types
          @normalized_types ||= {}
          @normalized_types[type] ||= TYPE_ALIASES.reduce(type) { |result, (pattern, replacement)| result.sub(pattern, replacement) }
        end
      end
    end
  end
end
