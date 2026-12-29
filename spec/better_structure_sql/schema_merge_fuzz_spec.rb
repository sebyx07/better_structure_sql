# frozen_string_literal: true

require 'spec_helper'
require 'better_structure_sql/dependency_resolver'
require 'better_structure_sql/schema_merge'

# A small database: refuses what a real one refuses, and gives the dump of what it holds
class ModelDatabase
  class Refused < StandardError; end

  # Kinds in the order of a dump => their section
  SECTIONS = { routine: :functions, table: :tables, index: :indexes, view: :views, trigger: :triggers }.freeze

  # { [kind, name] => what it is }: table: { columns: { name => type } }, index: { on:, column:, body: },
  # view: { reads: names of relations, column: one of the first of them, body: }, trigger: { on:, body: }, routine: { body:, mode: }
  attr_reader :objects

  # The table "table_home" stays, so that there always is one.
  # done: what the other branch did, by its outcome. Doing the same once more is no change, not an error
  def initialize(objects, done = Set[])
    @objects = objects
    @done = done
  end

  # A copy that ran the changes: [method, *arguments] each
  def after(*changes)
    objects, done, changes = Marshal.load(Marshal.dump([@objects, @done, changes]))
    ModelDatabase.new(objects, done).tap { |copy| changes.each { |change| copy.public_send(*change) } }
  end

  def add(kind, name, object)
    return if @done.include?([:add, kind, name]) && objects[[kind, name]] == object

    refuse if taken?(kind, name)
    store(kind, name, object)
    @done << [:add, kind, name]
  end

  def replace(kind, name, object)
    refuse if kind == :table || !objects.key?([kind, name])
    store(kind, name, object)
  end

  def drop(kind, name)
    return if @done.include?([:drop, kind, name])

    refuse if !objects.key?([kind, name]) || views_of(name).any? || name == 'table_home'
    delete { |key, object| key == [kind, name] || (kind == :table && object[:on] == name) }
  end

  def rename_table(name, new_name)
    return if @done.include?([:rename_table, name, new_name])

    refuse if !objects.key?([:table, name]) || taken?(:table, new_name) || name == 'table_home'
    @done << [:rename_table, name, new_name]
    objects[[:table, new_name]] = objects.delete([:table, name])
    objects.each_value do |object|
      object[:on] = new_name if object[:on] == name
      object[:reads]&.map! { |read| read == name ? new_name : read }
    end
  end

  def add_column(table, column, type)
    return if @done.include?([:add, table, column]) && columns(table)[column] == type

    refuse if columns(table).key?(column)
    columns(table)[column] = type
    @done << [:add, table, column]
  end

  def drop_column(table, column)
    return if @done.include?([:drop, table, column])

    refuse if !columns(table).key?(column) || columns(table).one? || views_of(table, column).any?
    columns(table).delete(column)
    @done << [:drop, table, column]
    delete { |_, object| object[:on] == table && object[:column] == column }
  end

  def change_column(table, column, type)
    refuse if !columns(table).key?(column) || views_of(table, column).any?
    columns(table)[column] = type
  end

  def rename_column(table, column, new_name)
    return if @done.include?([:rename_column, table, column, new_name])

    refuse if !columns(table).key?(column) || columns(table).key?(new_name)
    objects[[:table, table]][:columns] = columns(table).transform_keys { |name| name == column ? new_name : name }
    objects.each_value { |object| object[:column] = new_name if (object[:on] || object[:reads]&.first) == table && object[:column] == column }
    @done << [:rename_column, table, column, new_name]
  end

  # { kind => statements in dump order }
  def statements(dialect)
    SECTIONS.keys.index_with { |kind| names(kind).map { |name| statement(kind, name, objects[[kind, name]], dialect) } }
  end

  def dump(dialect)
    header = { postgresql: "SET client_encoding = 'UTF8';", sqlite: 'PRAGMA foreign_keys = ON;' }[dialect]
    sections = statements(dialect).reject { |_, texts| texts.empty? }.map do |kind, texts|
      BetterStructureSql::Section.new(kind: SECTIONS[kind], statements: texts.map { |sql| BetterStructureSql::Statement.new(name: kind, sql:) }).to_sql
    end
    "#{[header, *sections].join.sub(/\A\n+/, '')}\n"
  end

  private

  def refuse = raise(Refused)

  def delete(&)
    gone = objects.select(&).keys
    gone.each { |key| objects.delete(key) }
    @done.merge(gone.map { |key| [:drop, *key] })
  end

  def taken?(kind, name)
    (%i[table view].include?(kind) ? %i[table view] : [kind]).any? { |other| objects.key?([other, name]) }
  end

  def store(kind, name, object)
    columns(object[:on]) if object[:on]
    refuse if object[:reads]&.any? { |read| read == name || !taken?(:view, read) }
    refuse if object[:column] && !columns(object[:on] || object[:reads].first).key?(object[:column])
    objects[[kind, name]] = object
    refuse if resolver.cycles.any?
  end

  def columns(table)
    objects.fetch([:table, table]) { refuse }[:columns]
  end

  def views_of(name, column = nil)
    objects.select { |(kind, _), object| kind == :view && object[:reads].include?(name) && (column.nil? || object[:column] == column) }
  end

  def resolver
    objects.keys.filter_map { |kind, name| name if kind == :view }.sort.each_with_object(BetterStructureSql::DependencyResolver.new) do |name, resolver|
      resolver.add_object(name, depends_on: objects[[:view, name]][:reads])
    end
  end

  def names(kind)
    return resolver.resolve if kind == :view

    objects.select { |(other, _), _| other == kind }.sort_by { |(_, name), object| [object[:on].to_s, name] }.map { |(_, name), _| name }
  end

  def statement(kind, name, object, dialect)
    quote = ->(text) { dialect == :mysql ? "`#{text}`" : %("#{text}") }
    code = code(kind, quote[name], object, quote, dialect)
    return code unless object[:mode] && dialect == :mysql

    "SET @saved_sql_mode = @@sql_mode, sql_mode = '#{object[:mode]}';\n#{code}\nSET sql_mode = @saved_sql_mode;"
  end

  def code(kind, name, object, quote, dialect)
    block = "BEGIN\n  #{dialect == :mysql ? 'SET @x =' : 'SELECT'} 'it''s; #{object[:body]}';\nEND;"
    case [kind, dialect]
    in [:table, _] then "CREATE TABLE IF NOT EXISTS #{name} (\n#{object[:columns].map { |column, type| "  #{quote[column]} #{type}" }.join(",\n")}\n);"
    in [:index, _] then "CREATE INDEX #{name} ON #{quote[object[:on]]} (#{quote[object[:column]]}, #{object[:body]});"
    in [:view, _]
      column = object[:column] ? "#{quote[object[:reads].first]}.#{quote[object[:column]]} AS y, " : ''
      "CREATE OR REPLACE VIEW #{name} AS\nSELECT #{column}#{object[:body]} AS x#{" FROM #{object[:reads].map(&quote).join(', ')}" if object[:reads].any?};"
    in [:trigger, :postgresql] then "CREATE TRIGGER #{name} BEFORE UPDATE ON #{quote[object[:on]]} WHEN (#{object[:body]} > 0) EXECUTE FUNCTION suppress_redundant_updates_trigger();"
    in [:trigger, _] then "CREATE TRIGGER #{name} AFTER INSERT ON #{quote[object[:on]]} FOR EACH ROW #{block}"
    in [:routine, :postgresql] then "CREATE OR REPLACE FUNCTION public.#{name}()\n RETURNS void\nAS $function$\n#{block}\n$function$;"
    in [:routine, _] then "CREATE PROCEDURE #{name}()\n#{block}"
    end
  end
end

# Random changes on two branches. The merged dump must be the one of a database that ran both, or a conflict:
# a wrong merge without a conflict is the one thing the merge driver must never give. The same changes on every
# run; BSS_MERGE_ROUNDS=20000 draws that many from the seed of RSpec
RSpec.describe BetterStructureSql::SchemaMerge do
  let(:rounds) { Integer(ENV.fetch('BSS_MERGE_ROUNDS', 400)) }
  let(:words)  { %w[ant bee cat dog elk fox gnu hen] }
  let(:random) { Random.new(ENV.key?('BSS_MERGE_ROUNDS') ? RSpec.configuration.seed : 1) }

  def pick(list) = list.sample(random:)

  def names(database, kind) = database.objects.keys.filter_map { |other, name| name if other == kind }

  def new_object(database, kind, body)
    table = pick(names(database, :table))
    column = pick(database.objects[[:table, table]][:columns].keys)
    case kind
    when :table then { columns: { 'id' => 'bigint', pick(words) => 'text' } }
    when :index then { on: table, column:, body: }
    when :view
      reads = (names(database, :table) + names(database, :view)).sample(random.rand(3), random:)
      { reads:, column: (pick(database.objects[[:table, reads.first]][:columns].keys) if reads.any? && database.objects.key?([:table, reads.first])), body: }
    when :trigger then { on: table, body: }
    when :routine then { body:, mode: pick([nil, 'ANSI_QUOTES']) }
    end
  end

  def change(database, dialect, body)
    kinds = ModelDatabase::SECTIONS.keys - (dialect == :sqlite ? [:routine] : [])
    kind, name = pick(database.objects.keys)
    table = pick(names(database, :table))
    column = pick(database.objects[[:table, table]][:columns].keys)
    case random.rand(9)
    when 0, 1 then [:add, *new_name(pick(kinds), dialect, body)].then { |change| change.push(new_object(database, change[1], body)) }
    when 2 then [:drop, kind, name]
    when 3 then [:replace, kind, name, new_object(database, kind, body)]
    when 4 then [:rename_table, table, "table_#{pick(words)}"]
    when 5, 6 then [:add_column, table, pick(words), "varchar(#{body})"]
    when 7 then pick([[:drop_column, table, column], [:change_column, table, column, "varchar(#{body})"]])
    when 8 then [:rename_column, table, column, pick(words)]
    end
  end

  # Two tables can have an index of one name in MySQL, and a trigger of one name in PostgreSQL. The model does
  # not know that, so there no two branches use the same name
  def new_name(kind, dialect, body)
    [kind, [kind, pick(words), (body if [%i[mysql index], %i[postgresql trigger]].include?([dialect, kind]))].compact.join('_')]
  end

  # One change the database accepts
  def possible_change(database, dialect, body)
    loop do
      change = change(database, dialect, body)
      database.after(change)
      return change
    rescue ModelDatabase::Refused
      next
    end
  end

  # The changes of a branch, without those no dump tells about: something changed twice, or replaced by its equal
  def changes(database, dialect, body)
    loop do
      list = Array.new(random.rand(1..3)).reduce([]) { |changes, _| changes << possible_change(database.after(*changes), dialect, body) }
      return list unless changed_twice?(list) || replaced_by_equal?(database, list) || hidden_by_new_table?(list)
    end
  end

  def changed_twice?(changes)
    changes.combination(2).any? do |earlier, later|
      new = left_by(*earlier)
      new << [:table, earlier[1]] if later.first == :drop && earlier.first.end_with?('_column')
      new.intersect?([taken_by(*later), ([:table, later[1]] if earlier.first == :add && later.first.end_with?('_column'))])
    end
  end

  # A table that was changed and renamed, and a new one with its old name: the dump looks as if the old one was
  # changed, and the other one is new
  def hidden_by_new_table?(changes)
    changes.select { |method, *| method == :rename_table }.any? do |_, *names|
      changes.any? { |change| change.first(3) == [:add, :table, names.first] } && changes.any? { |method, table| method.end_with?('_column') && names.include?(table) }
    end
  end

  # Sometimes both branches have one change, as after a cherry-pick
  def with_shared_change(base, changes, others)
    return changes unless random.rand(4).zero?

    list = changes.dup.insert(random.rand(0..changes.size), pick(others))
    base.after(*list)
    changed_twice?(list) || replaced_by_equal?(base, list) ? changes : list
  rescue ModelDatabase::Refused
    changes
  end

  # What a change needs to be there: [kind, name] or [table, column]
  def taken_by(method, *names)
    return [:table, names.first] if method == :rename_table

    names.first(2) unless method.start_with?('add')
  end

  def left_by(method, *names)
    case method
    when :rename_table then [[:table, names.last]]
    when :rename_column then [names.values_at(0, 2)]
    when :drop, :drop_column then []
    when :add, :replace then [names.first(2), [:table, names.last[:on]], [names.last[:on], names.last[:column]]]
    else [names.first(2)]
    end
  end

  def replaced_by_equal?(database, changes)
    parts = [database, database.after(*changes)].map do |one|
      one.objects.flat_map { |(kind, name), object| [[[kind, name], object], *object[:columns]&.map { |column, type| [[name, column], type] }] }.to_h
    end
    gone = changes.flat_map { |method, *names| method.start_with?('drop', 'rename') ? [names.first(2)] : [] }
    # A table that was dropped and is there again with a column it had looks like a table that was changed
    gone += parts.first.keys.select { |name, _| gone.include?([:table, name]) }
    gone.any? { |key| parts.first.key?(key) && parts.first[key] == parts.last[key] }
  end

  # Both branches may leave an object in the same shape, but not by the same changes: one renames a table, the other
  # drops it and adds the same under the new name. The dumps are equal there, and no database runs both. What
  # one of them did to such objects is enough then.
  def without_same_by_other_means(base, ours, theirs)
    # Two hashes are equal whatever the order of their keys is, two tables are not
    after = [ours, theirs].map { |changes| base.after(*changes).objects.transform_values { |object| [object, object[:columns].to_a] } }
    both = [ours, theirs].map { |changes| changes.flat_map { |change| subjects(*change) } }.reduce(:&)
    alike, rest = [ours, theirs].map { |changes| changes.partition { |change| subjects(*change).intersect?(both) } }.transpose
    # A table one of them renamed and the other one dropped is gone on both sides, but the new one is not
    return [] unless both.any? && alike.flatten(1).flat_map { |change| subjects(*change) }.all? { |key| after.first[key] == after.last[key] }

    [[ours, rest.last], [rest.first, theirs]]
  end

  # The objects a change is about
  def subjects(method, *names)
    return [[:table, names.first]] if method.end_with?('_column')

    method == :rename_table ? names.map { |name| [:table, name] } : [names.first(2)]
  end

  def random_database(dialect)
    start = ModelDatabase.new({ [:table, 'table_home'] => { columns: { 'id' => 'bigint', 'ant' => 'text', 'bee' => 'text' } } })
    changes = Array.new(6).reduce([]) { |list, _| list << possible_change(start.after(*list), dialect, 1) }
    ModelDatabase.new(start.after(*changes).objects)
  end

  # A database that ran both branches, one after the other
  def possible_databases(base, ours, theirs) = databases_after(base, [ours + theirs, theirs + ours])

  # The same with the changes of one between those of the other, as migrations run by their time. For branches that
  # cannot run in either order: where both orders work, the merge has to be the result of one, in all tables
  def interleaved_databases(base, ours, theirs)
    size = ours.size + theirs.size
    orders = (0...size).to_a.combination(ours.size).map do |places|
      branches = { true => ours.each, false => theirs.each }
      Array.new(size) { |place| branches[places.include?(place)].next }
    end
    databases_after(base, orders)
  end

  def databases_after(base, orders)
    orders.filter_map do |changes|
      base.after(*changes)
    rescue ModelDatabase::Refused
      nil
    end
  end

  # Statements by kind. Of several valid orders of views any will do, everything else has one
  def listed(sql, dialect)
    texts = described_class::Dump.new(sql, dialect:, path: 'structure.sql').entries.map(&:text)
    views, others = texts.partition { |text| text.include?(' VIEW ') }
    [others, views.sort]
  end

  def loads?(sql)
    created = sql.scan(/^CREATE (?:TABLE IF NOT EXISTS|OR REPLACE VIEW) \W(\w+)\W(?: AS\nSELECT .*? AS x(?: FROM (.*))?;)?/)
    created.each_with_index.all? { |(_, reads), index| (reads.to_s.scan(/(?:view|table)_\w+/) - created.first(index).map(&:first)).empty? }
  end

  %i[postgresql mysql sqlite].each do |dialect|
    it "gives the #{dialect} dump of a database that has the changes of both branches, or a conflict" do
      results = Array.new(rounds) do
        base = random_database(dialect)
        ours = changes(base, dialect, 2)
        theirs = with_shared_change(base, changes(base, dialect, 3), ours)
        dumps = [base, base.after(*ours), base.after(*theirs)].map { |database| database.dump(dialect) }
        merge = described_class.new(*dumps)
        next :conflict if merge.conflicts.any?

        possible = possible_databases(base, ours, theirs).map { |database| listed(database.dump(dialect), dialect) }
        next :merged if possible.include?(listed(merge.to_s, dialect)) && loads?(merge.to_s)

        interleaved = possible.many? ? [] : interleaved_databases(base, ours, theirs).map { |database| listed(database.dump(dialect), dialect) }
        next :merged if interleaved.include?(listed(merge.to_s, dialect)) && loads?(merge.to_s)

        others = without_same_by_other_means(base, ours, theirs).flat_map { |changes| possible_databases(base, *changes) }.map { |database| listed(database.dump(dialect), dialect) }
        next :equal if others.include?(listed(merge.to_s, dialect)) && loads?(merge.to_s)

        raise "ours: #{ours}\ntheirs: #{theirs}\npossible: #{possible.size}\n\nbase\n#{dumps[0]}\nours\n#{dumps[1]}\ntheirs\n#{dumps[2]}\nmerged\n#{merge}"
      end

      # Or the driver would be of no use
      expect(results.count(:merged)).to be > rounds * 0.4
    end
  end
end
