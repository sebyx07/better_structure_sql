# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Primary key, unique, check, exclusion and (PostgreSQL 18+) not-null constraints
      module Constraints
        # Nothing but column names: no INCLUDE, WITH, DEFERRABLE or WITHOUT OVERLAPS
        PLAIN_PRIMARY_KEY = /\APRIMARY KEY \((?:[^"()A-Z]|"(?:[^"]|"")*+")++\)\z/

        # Where WITH (...) belongs in the definition of a primary key or unique constraint
        AFTER_KEY_COLUMNS = /(?: DEFERRABLE(?: INITIALLY DEFERRED)?)?\z/

        # Suffix of the constraint names PostgreSQL generates
        KEY_LABELS = { primary_key: 'pkey', unique: 'key', exclusion: 'excl' }.freeze

        # NAMEDATALEN - 1
        MAX_IDENTIFIER_BYTES = 63

        CONSTRAINT_KEYS = %i[name definition type validated columns added].freeze

        private_constant :PLAIN_PRIMARY_KEY, :AFTER_KEY_COLUMNS, :KEY_LABELS, :MAX_IDENTIFIER_BYTES, :CONSTRAINT_KEYS

        private

        # Batch fetch the constraints of multiple tables, except foreign keys
        #
        # Includes what a table inherits (:inherited); {#dumped_constraints} picks what the dump repeats.
        # PostgreSQL 18+ has a constraint for every NOT NULL column: they have a :definition only when
        # the dump may need it, because pg_get_constraintdef is the slowest part of this query.
        # Nearly all of them are over one column, which is looked up directly: collecting it like the columns
        # of a key took a third of the time.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Table oids
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of constraint hashes
        def fetch_all_constraints(connection, oids)
          query = <<~SQL.squish
            SELECT
              con.conrelid AS table_oid,
              con.oid,
              NULLIF(con.conparentid, 0) AS parent_oid,
              con.conname AS name,
              CASE WHEN con.contype <> 'n' OR NOT con.convalidated OR EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = con.conrelid)
                   THEN pg_get_constraintdef(con.oid) END AS definition,
              con.contype AS type,
              con.convalidated AS validated,
              con.conislocal AS local,
              con.coninhcount > 0 AS inherited,
              con.connoinherit AS no_inherit,
              #{added_after_children('con')} AS added_after_children,
              CASE WHEN con.contype IN ('p', 'u') THEN #{options_list('idx.reloptions')} END AS index_options,
              CASE WHEN cardinality(con.conkey) = 1 THEN (
                SELECT json_build_array(a.attname) FROM pg_attribute a WHERE a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
              ) ELSE (
                SELECT json_agg(a.attname ORDER BY array_position(con.conkey, a.attnum))
                FROM pg_attribute a
                WHERE a.attrelid = con.conrelid AND a.attnum = ANY (con.conkey)
              ) END AS columns,
              CASE WHEN con.conparentid <> 0 THEN (
                SELECT json_agg(a.attname ORDER BY a.attnum) FROM pg_attribute a WHERE a.attrelid = con.conindid
              ) END AS index_columns
            FROM pg_constraint con
            LEFT JOIN pg_class idx ON idx.oid = con.conindid
            WHERE con.conrelid IN (#{oid_list(oids)})
              AND con.contype IN ('p', 'u', 'c', 'x', 'n')
            ORDER BY con.conrelid, con.conname
          SQL

          result = Hash.new { |hash, key| hash[key] = [] }
          connection.select_all(query).each do |row|
            result[row['table_oid']] << build_constraint(row)
          end
          result
        end

        # Make the constraints that no parent has any more a child's own
        #
        # When a parent drops a column with its constraints, a child that keeps the column keeps them too,
        # but PostgreSQL still marks them as inherited.
        #
        # @param constraints [Hash<Integer, Array<Hash>>] Constraints by table oid
        # @param parents [Hash<Integer, Array<Hash>>] Parents by oid of the inheritance child
        def adopt_orphaned_constraints(constraints, parents)
          identity = ->(constraint) { constraint.values_at(:type, constraint[:type] == :not_null ? :columns : :name) }

          parents.each do |oid, list|
            given = list.flat_map { |parent| constraints.fetch(parent[:oid], []) }.reject { |constraint| constraint[:no_inherit] }.to_set(&identity)
            constraints.fetch(oid, []).each do |constraint|
              constraint.merge!(inherited: false, local: true) if constraint[:inherited] && given.exclude?(identity[constraint])
            end
          end
        end

        # Build a constraint hash from a constraint row
        #
        # @param row [Hash] Row from fetch_all_constraints
        # @return [Hash] Constraint metadata
        def build_constraint(row)
          {
            oid: row['oid'],
            parent_oid: row['parent_oid'],
            name: row['name'],
            definition: constraint_definition(row),
            type: constraint_type(row['type']),
            validated: row['validated'],
            columns: JSON.parse(row['columns'] || '[]'),
            index_columns: JSON.parse(row['index_columns'] || '[]'),
            local: row['local'],
            inherited: row['inherited'],
            no_inherit: row['no_inherit'],
            added_after_children: row['added_after_children']
          }
        end

        # pg_get_constraintdef leaves out the storage parameters of primary key and unique indexes
        def constraint_definition(row)
          definition = stable_sql(row['definition'])
          return definition unless row['index_options']

          definition.sub(AFTER_KEY_COLUMNS) { |timing| " WITH (#{row['index_options']})#{timing}" }
        end

        # SQL condition: a constraint that is NOT VALID in an inheritance parent and in a child
        #
        # A child created after it would inherit it as valid, so it is added once all tables exist
        # (fetch_table_settings). Partitions need no such thing: they are nested in their parent.
        # PostgreSQL 18+ also has checks that are NOT ENFORCED, and never valid.
        #
        # This reads the constraints of the whole database. A function such as pg_get_constraintdef would fail here
        # on a table that another session drops in the meantime, for example a temporary one.
        #
        # @param constraint [String] Alias of pg_constraint
        # @return [String] SQL condition
        def added_after_children(constraint)
          <<~SQL.squish
            #{constraint}.oid IN (
              SELECT late.oid
              FROM pg_constraint late
              JOIN pg_inherits i ON i.inhparent = late.conrelid
              JOIN pg_class child ON child.oid = i.inhrelid AND NOT child.relispartition AND #{dumped_relation('child')}
              JOIN pg_constraint copy ON copy.conrelid = child.oid AND copy.contype = late.contype
                AND (copy.conname = late.conname OR copy.contype = 'n')
              WHERE late.contype IN ('c', 'n') AND NOT late.convalidated AND late.coninhcount = 0
                AND copy.coninhcount > 0 AND NOT copy.convalidated
                AND COALESCE((to_jsonb(late) ->> 'conenforced')::boolean, true)
            )
          SQL
        end

        # Constraints the dump of a table has to spell out
        #
        # @param constraints [Array<Hash>] Constraints from fetch_all_constraints
        # @param parent_constraints [Array<Hash>] Constraints of the parent of a partition, empty for other tables
        # @param partition [Symbol, nil] :of or :attached, nil when the table is not a partition
        # @param own_not_null [Array<Hash>] Not-null constraints of columns an inheritance child does not list
        # @return [Array<Hash>] Constraint metadata
        def dumped_constraints(constraints, parent_constraints, partition, own_not_null)
          pending = parent_constraints.reject { |constraint| constraint[:validated] }.pluck(:name)

          constraints.select do |constraint|
            if constraint[:added_after_children]
              false
            elsif constraint[:type] == :not_null && constraint[:validated]
              own_not_null.include?(constraint)
            elsif !constraint[:inherited] || partition.nil?
              !constraint[:inherited] || constraint[:local]
            elsif inherited_key?(constraint)
              !constraint[:generated]
            else
              # ATTACH needs the checks of the parent. One the parent has NOT VALID is added to the parent
              # after its partitions, and leaves those that validated it already as they are.
              constraint[:validated] && (partition == :attached || pending.include?(constraint[:name]))
            end
          end
        end

        def constraint_metadata(constraint)
          constraint.slice(*CONSTRAINT_KEYS)
        end

        # Definition of a primary key that says more than its columns
        def special_primary_key(constraint)
          constraint[:definition] unless constraint[:definition].match?(PLAIN_PRIMARY_KEY)
        end

        def inherited_key?(constraint)
          constraint[:inherited] && KEY_LABELS.key?(constraint[:type])
        end

        # Mark the keys a partition gets from its parent, name included, as :generated
        #
        # Long names are shortened to the same text for several partitions. PostgreSQL then numbers
        # them in creation order, so a name counts as generated when the ones before it are taken.
        #
        # @param partitions [Array<Array(String, Integer, Integer)>] Name, oid and parent oid in creation order
        # @param constraints [Hash<Integer, Array<Hash>>] Constraints by table oid
        def mark_generated_keys(partitions, constraints)
          definitions = constraints.each_value.flat_map { |list| list.map { |constraint| constraint.values_at(:oid, :definition) } }.to_h
          taken = Hash.new { |hash, parent_oid| hash[parent_oid] = constraints[parent_oid].to_set { |constraint| constraint[:name] } }
          partitions.each do |table_name, oid, parent_oid|
            keys = constraints[oid].select { |constraint| inherited_key?(constraint) }
            keys.each do |key|
              key[:generated] = key[:definition] == definitions[key[:parent_oid]] && key[:name] == next_key_name(table_name, key, taken[parent_oid])
            end
            taken[parent_oid].merge(keys.pluck(:name))
          end
        end

        # Mark the keys that need a statement of their own as :added, :after_table or :after_attach
        #
        # PostgreSQL makes one constraint of equal keys in one CREATE TABLE: the primary key would get the name
        # of a UNIQUE constraint, which is gone. For the same reason it would give a key of a partition to its
        # parent, which needs one of its own there. Keys over the same columns count as equal: later is never wrong.
        #
        # @param constraints [Array<Hash>] Constraints of one table
        def mark_late_keys(constraints)
          keys = constraints.select { |constraint| KEY_LABELS.key?(constraint[:type]) }
          keys.group_by { |key| [key[:type] == :exclusion, key[:columns]] }.each_value do |equal|
            first = equal.find { |key| key[:inherited] } || equal.find { |key| key[:type] == :primary_key } || equal.first
            (equal - [first]).each { |key| key[:added] = first[:inherited] && !key[:inherited] ? :after_attach : :after_table }
          end
        end

        def next_key_name(table_name, key, taken)
          columns = key[:index_columns].join('_') unless key[:type] == :primary_key
          label = KEY_LABELS.fetch(key[:type])
          name = generated_name(table_name, columns, label)
          number = 0
          name = generated_name(table_name, columns, "#{label}#{number += 1}") while taken.include?(name)
          name
        end

        # Name PostgreSQL gives an object that was created without one: "<table>_<column>_<label>",
        # shortened by cutting the longer of table and column (makeObjectName in the PostgreSQL source)
        #
        # @param table [String] Table name
        # @param column [String, nil] Column name, or several joined by "_"
        # @param label [String] Suffix
        # @return [String]
        def generated_name(table, column, label)
          parts = [table, column].compact
          room = MAX_IDENTIFIER_BYTES - label.bytesize - parts.size
          sizes = parts.map(&:bytesize)
          sizes[sizes.first > sizes.last ? 0 : -1] -= 1 while sizes.sum > room

          [*parts.zip(sizes).map { |part, size| part.byteslice(0, size).scrub('') }, label].join('_')
        end

        # Convert PostgreSQL constraint type code to symbol
        #
        # @param type_code [String] PostgreSQL constraint type code
        # @return [Symbol] Constraint type (:primary_key, :unique, :check, :exclusion, :not_null, :unknown)
        def constraint_type(type_code)
          case type_code
          when 'p' then :primary_key
          when 'u' then :unique
          when 'c' then :check
          when 'x' then :exclusion
          when 'n' then :not_null
          else :unknown
          end
        end
      end
    end
  end
end
