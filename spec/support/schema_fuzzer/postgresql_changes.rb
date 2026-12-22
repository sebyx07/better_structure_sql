# frozen_string_literal: true

require_relative 'model'
require_relative 'postgresql_types'

module SchemaFuzzer
  # ALTER, RENAME and DROP: catalogs that no single CREATE statement leaves behind
  module PostgresqlChanges
    include PostgresqlTypes

    ALTERABLE_TYPES = %i[enum composite].freeze

    private

    def add_column
      relation = dice.pick(relations(:table, :partitioned) - @row_types)
      return unless relation

      columns, parts = new_columns(relation.name, 1)
      relation.columns += columns if add("ALTER TABLE #{quote(relation.name)} ADD COLUMN #{parts.first}")
    end

    # Leaves a hole in the attribute numbers
    def drop_column
      relation = dice.pick(relations(:table, :partitioned))
      return if relation.columns.size < 2

      column = dice.pick(relation.columns.reject { |candidate| relation.keys.flatten.include?(candidate) })
      relation.columns -= [column] if column && add("ALTER TABLE #{quote(relation.name)} DROP COLUMN #{quote(column.name)}")
    end

    def alter_column
      relation = dice.pick(relations(:table, :table, :partition, :partitioned))
      column = dice.pick(relation.columns.reject(&:generated))
      return unless column

      changes = ["SET DEFAULT #{default_for(column.family)}", 'DROP DEFAULT', 'DROP NOT NULL']
      # A known limit, as in pg_dump: attaching a partition clears its own mark on a constraint it also inherits
      changes << 'SET NOT NULL' unless since?(18) && @parents[relation]&.first&.kind == :partitioned
      add("ALTER TABLE #{quote(relation.name)} ALTER COLUMN #{quote(column.name)} #{dice.pick(changes)}")
    end

    def alter_type
      type = dice.pick(@types.select { |candidate| ALTERABLE_TYPES.include?(candidate.family) })
      return unless type

      if type.family == :composite
        change = dice.pick(['ADD ATTRIBUTE "added \"\" one" integer CASCADE', 'ALTER ATTRIBUTE a TYPE varchar(40) CASCADE'])
        add("ALTER TYPE #{qualified(type.name)} #{change}") && type.literals = []
      elsif type.literals.any?
        label = plain_literal("renamed #{dice.between(1, 999)}")
        old = dice.pick(type.literals)
        type.literals = type.literals - [old] + [label] if add("ALTER TYPE #{qualified(type.name)} RENAME VALUE #{old} TO #{label}")
      end
    end

    def table_setting
      relation = dice.pick(relations(:table, :table, :partition, :matview))
      return unless relation

      table = "ALTER #{relation.kind == :matview ? 'MATERIALIZED VIEW' : 'TABLE'} #{quote(relation.name)}"
      column = dice.pick(relation.columns.reject { |candidate| candidate.generated == :virtual })
      index = dice.pick(@indexes.select { |entry| entry[1].equal?(relation) })
      settings = ['SET (autovacuum_vacuum_threshold = 77)']
      settings.push('REPLICA IDENTITY FULL', 'REPLICA IDENTITY NOTHING') unless relation.kind == :matview
      settings << "CLUSTER ON #{quote(index.first)}" if index
      settings << "REPLICA IDENTITY USING INDEX #{quote(index.first)}" if index&.last
      if column
        settings.push("ALTER COLUMN #{quote(column.name)} SET STATISTICS #{dice.pick([0, 500])}", "ALTER COLUMN #{quote(column.name)} SET (n_distinct = -0.5)")
        settings.push("ALTER COLUMN #{quote(column.name)} SET STORAGE EXTERNAL", "ALTER COLUMN #{quote(column.name)} SET COMPRESSION pglz") if column.type == 'text'
      end
      add("#{table} #{dice.pick(settings)}")
    end

    def rename
      case dice.pick(%i[table column type sequence index view])
      when :index then rename_index
      when :view
        view = dice.pick(relations(:view, :matview))
        rename_object(view.kind == :view ? 'VIEW' : 'MATERIALIZED VIEW', view) if view
      when :table then rename_object('TABLE', dice.pick(tables))
      when :type then rename_object('TYPE', dice.pick(renamable_types))
      when :column then rename_column(dice.pick(relations(:table, :partitioned)))
      when :sequence then rename_sequence
      end
    end

    # Not the types of an extension, which CREATE EXTENSION creates under their own name, nor ranges,
    # whose constructor functions keep the old name for good
    def renamable_types = @types.reject { |type| @extensions.include?(type.name) || type.family == :custom_range }

    # Constraints, indexes and sequences keep the names derived from the old one
    def rename_object(kind, object)
      return unless object

      name = dice.name(:relation)
      return unless add("ALTER #{kind} #{qualified(object.name)} RENAME TO #{quote(name)}")

      retarget(quote(object.name), quote(name))
      object.name = name
    end

    def rename_column(relation)
      column = dice.pick(relation.columns)
      name = dice.name(relation.name)
      return unless column && add("ALTER TABLE #{quote(relation.name)} RENAME COLUMN #{quote(column.name)} TO #{quote(name)}")

      retarget("#{quote(relation.name)}.#{quote(column.name)}", "#{quote(relation.name)}.#{quote(name)}")
      column.name = name
    end

    def rename_sequence
      sequence = dice.pick(@sequences)
      name = dice.name(:relation)
      return unless sequence && add("ALTER SEQUENCE #{quote(sequence)} RENAME TO #{quote(name)}")

      @sequences[@sequences.index(sequence)] = name
      retarget(quote(sequence), quote(name))
    end

    def rename_index
      index = dice.pick(@indexes)
      name = dice.name(:relation)
      return unless index && add("ALTER INDEX #{quote(index.first)} RENAME TO #{quote(name)}")

      retarget(quote(index.first), quote(name))
      index[0] = name
    end

    def retarget(old, new)
      @comment_targets.map! { |target| target.gsub(old) { new } }
    end

    def drop_table
      relation = dice.pick(relations(:table))
      return if relations(:table).size < 3

      @relations.delete(relation) if add("DROP TABLE #{quote(relation.name)}")
    end
  end
end
