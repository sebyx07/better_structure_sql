# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # Neighbouring changed lines with their context. The starts are 1-based line numbers inside the object
    Hunk = Data.define(:old_start, :new_start, :lines) do
      # @return [String] Unified diff header, e.g. "@@ -3,4 +3,5 @@"
      def header
        "@@ -#{old_start},#{lines.count { |line| line.kind != :added }} +#{new_start},#{lines.count { |line| line.kind != :removed }} @@"
      end
    end

    # One added, removed or changed object
    #
    # action:      :added, :removed or :changed
    # object_type: what it is ("table", "index", "foreign key", "comment", "migration", ...)
    # name:        its name, with the table for objects that belong to one ("index_users_on_email on users")
    # old_sql:     its SQL in the old dump, nil when added
    # new_sql:     its SQL in the new dump, nil when removed
    # dialect:     :postgresql, :mysql or :sqlite
    Change = Data.define(:action, :object_type, :name, :old_sql, :new_sql, :dialect)

    # Line diff, risks and text of a change
    class Change
      PREFIXES = { context: ' ', removed: '-', added: '+' }.freeze

      # Where the text naming an unknown statement is cut off
      MAX_TEXT_NAME = 80

      # @param key [ObjectKey]
      # @param old_sql [String, nil]
      # @param new_sql [String, nil]
      # @param dialect [Symbol]
      # @return [Change]
      def self.between(key, old_sql, new_sql, dialect)
        action = if old_sql.nil? then :added
                 elsif new_sql.nil? then :removed
                 else :changed
                 end
        name = key.unknown? && key.name.length > MAX_TEXT_NAME ? "#{key.name[0, MAX_TEXT_NAME - 3]}..." : key.name
        new(action:, object_type: key.object_type, name:, old_sql:, new_sql:, dialect:)
      end

      # @return [Array<Risk>] What the change is known to cost; empty means nothing known, not nothing
      def risks
        Risk.of(self)
      end

      # @return [Boolean] Whether going from the old to the new schema loses data or fails on the data there is
      def destructive?
        risks.any? { |risk| risk.label == :destructive }
      end

      # @param context [Integer] Unchanged lines to keep around each change
      # @return [Array<Hunk>] Line diff of the object; one hunk with every line when it was added or removed
      def hunks(context: 3)
        lines = diff_lines
        changed = lines.each_index.reject { |index| lines[index].kind == :context }
        runs = changed.slice_when { |left, right| right - left > (2 * context) + 1 }

        done = old_start = new_start = 0
        runs.map do |run|
          first = [run.first - context, 0].max
          skipped = lines[done...first]
          old_start += skipped.count { |line| line.kind != :added }
          new_start += skipped.count { |line| line.kind != :removed }
          done = first
          Hunk.new(old_start: old_start + 1, new_start: new_start + 1, lines: lines[first..(run.last + context)])
        end
      end

      # @return [String] Title, risks and line diff; an added or removed migration version is its own title
      def to_s
        title = "#{action} #{object_type} #{name}"
        return title if object_type == ObjectKey::MIGRATIONS && action != :changed

        [title, *risks.map { |risk| "! #{risk}" }, *hunks.flat_map { |hunk| text_lines(hunk) }].join("\n")
      end

      private

      def text_lines(hunk)
        lines = hunk.lines.map { |line| "#{PREFIXES.fetch(line.kind)}#{line.line}" }
        action == :changed ? [hunk.header, *lines] : lines
      end

      def diff_lines
        old_lines, new_lines = [old_sql, new_sql].map { |sql| sql.to_s.lines(chomp: true) }
        return LineDiff.new(old_lines, new_lines).lines unless action == :changed && %w[table type].include?(object_type)

        definition_lines(*[old_lines, new_lines].map { |lines| lines.one? ? Definition.new(lines.first, dialect).lines : lines })
      end

      # The comma a last column gains when another one follows it is not a change
      def definition_lines(old_lines, new_lines)
        lines = LineDiff.new(old_lines, new_lines) { |line| line.delete_suffix(',') }.lines
        lines.all? { |line| line.kind == :context } ? LineDiff.new(old_lines, new_lines).lines : lines
      end
    end
  end
end
