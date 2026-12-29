# frozen_string_literal: true

module BetterStructureSql
  # The column defaults, checks and exclusion constraints that are added to their tables later
  #
  # CREATE TABLE cannot contain one whose function needs the table itself ({CreationOrder#detached?}).
  # This class takes them out of the tables and lists them for {Generators::TablePartGenerator}.
  #
  # Setting the default of a table also sets that of its partitions and inheritance children.
  # So it waits until all of them exist, and those with another default get theirs back after it.
  #
  # Views and domains have none of this: {.split_views}, {.split_materialized_views}, {.split_domains}.
  class DetachedParts
    # A table or partition
    #
    # owner:   the table its dependency keys name: for a partition, the root of its tree
    # parents: names of the tables it is a partition or child of
    Member = Data.define(:table, :owner, :parents) do
      # @return [String]
      def name = table[:name]
    end

    # @param views [Array<Hash>] Views from introspection
    # @param creation_order [CreationOrder]
    # @return [Array(Array<Hash>, Array<Hash>)] The views without the defaults whose function needs the view, and
    #   those defaults: views that exist already (:exists), with one of :column_defaults each
    def self.split_views(views, creation_order)
      defaults = []
      remaining = views.map do |view|
        detached, others = Array(view[:column_defaults]).partition do |setting|
          creation_order.detached?(CreationOrder.default_key(view[:name], setting[:column]))
        end
        defaults.concat(detached.map { |setting| { **view.slice(:schema, :name), exists: true, column_defaults: [setting] } })
        detached.any? ? view.merge(column_defaults: others) : view
      end
      [remaining, defaults]
    end

    # @param views [Array<Hash>] Materialized views from introspection
    # @param creation_order [CreationOrder]
    # @return [Array(Array<Hash>, Array<Hash>, Array<Hash>, Array<Hash>)] The views without the indexes and statistics
    #   whose function needs the view, then those indexes, those statistics, and the CLUSTER ON settings that name such an index
    def self.split_materialized_views(views, creation_order)
      indexes = []
      statistics = []
      settings = []
      remaining = views.map do |view|
        late_indexes, own_indexes = Array(view[:indexes]).partition { |index| creation_order.detached?(CreationOrder.view_index_key(index[:name])) }
        late_statistics, own_statistics = Array(view[:statistics]).partition { |object| creation_order.detached?(CreationOrder.view_statistics_key(object[:name])) }
        next view if late_indexes.empty? && late_statistics.empty?

        indexes.concat(late_indexes)
        statistics.concat(late_statistics)
        late_cluster = late_indexes.pluck(:name).include?(view[:cluster_index])
        settings << { table: view[:name], cluster_index: view[:cluster_index] } if late_cluster
        view.merge(indexes: own_indexes, statistics: own_statistics, cluster_index: (view[:cluster_index] unless late_cluster))
      end
      [remaining, indexes, statistics, settings]
    end

    # @param domains [Array<Hash>] Domains from introspection
    # @param creation_order [CreationOrder]
    # @return [Array(Array<Hash>, Array<Hash>)] The domains without the defaults and checks that need the domain, and
    #   those: domains that exist already (:exists), with the :default or one of the :constraints each
    def self.split_domains(domains, creation_order)
      parts = []
      remaining = domains.map do |domain|
        existing = { **domain.slice(:schema, :name, :type), exists: true, constraints: [] }
        if creation_order.detached?(CreationOrder.domain_default_key(domain[:name]))
          parts << existing.merge(default: domain[:default])
          domain = domain.merge(default: nil)
        end
        detached, others = Array(domain[:constraints]).partition { |constraint| creation_order.detached?(CreationOrder.check_key(domain[:name], constraint[:name])) }
        parts.concat(detached.map { |constraint| existing.merge(constraints: [constraint]) })
        detached.any? ? domain.merge(constraints: others) : domain
      end
      [remaining, parts]
    end

    # @param tables [Array<Hash>] Tables from introspection, inheritance parents before their children
    # @param creation_order [CreationOrder]
    def initialize(tables, creation_order)
      @tables = tables
      @creation_order = creation_order
      @members = tables.flat_map { |table| members(table, table[:name], Array(table[:inherits])) }
      @by_name = @members.index_by(&:name)
      @defaults = {}
      @positions = @members.each_with_index.to_h { |member, index| [member.name, index] }
      @children = @members.each_with_object(Hash.new { |hash, name| hash[name] = [] }) do |member, children|
        member.parents.each { |parent| children[parent] << member }
      end
    end

    # @return [Array<Hash>] The tables without these parts
    def remaining_tables
      @tables.map { |table| without_parts(table, table[:name]) }
    end

    # @return [Array<Hash>] The parts: :key and :needs (dependency keys), :owner, :table, and
    #   :column with its :default (nil: none) or :constraint with its :definition
    def parts
      columns = Hash.new { |hash, column| hash[column] = [] }
      @members.each { |member| column_names(member).each { |column| columns[column] << member if detached_default?(member.owner, column) } }
      columns.flat_map { |column, members| defaults(column, members) } + constraints
    end

    private

    def members(table, owner, parents)
      [Member.new(table:, owner:, parents:), *Array(table[:partitions]).flat_map { |partition| members(partition, owner, [table[:name]]) }]
    end

    def detached_default?(owner, column) = @creation_order.detached?(CreationOrder.default_key(owner, column))

    def detached_constraint?(owner, constraint)
      %i[check exclusion].include?(constraint[:type]) && @creation_order.detached?(CreationOrder.check_key(owner, constraint[:name]))
    end

    def without_parts(table, owner)
      table.merge(
        columns: table[:columns].map { |column| detached_default?(owner, column[:name]) ? column.merge(default: nil) : column },
        column_settings: Array(table[:column_settings]).map { |setting| detached_default?(owner, setting[:column]) ? setting.except(:default) : setting },
        parent_settings: Array(table[:parent_settings]).reject { |parent| parent[:setting] == :default && detached_default?(parent[:name], parent[:column]) },
        constraints: table[:constraints].reject { |constraint| detached_constraint?(owner, constraint) },
        partitions: Array(table[:partitions]).map { |partition| without_parts(partition, owner) }
      )
    end

    # The defaults of one column, parents first: when a table is reached, it is known which
    # statements for its parents have changed its default
    #
    # @param members [Array<Member>] The tables that have it as a detached default
    def defaults(column, members)
      causes = {} # Table name => parts that change it; the ones a later part follows no longer count
      with_descendants(members).filter_map do |member|
        changed_by = causes.fetch(member.name, [])
        next unless changed_by.any? || detached_default?(member.owner, column)

        default = default_of(member, column)
        # What no parent changes was created without the default
        next if changed_by.empty? ? default.nil? : changed_by.all? { |part| part[:default] == default }

        family = descendants(member)
        needs = [member, *family].map { |relative| CreationOrder.relation_key(relative.owner) }.uniq + changed_by.pluck(:key)
        part = { key: CreationOrder.default_key(member.owner, column), needs:, owner: member.owner, table: member.name, column:, default: }
        family.each { |relative| causes[relative.name] = causes.fetch(relative.name, []) - changed_by + [part] }
        part
      end
    end

    # Partitions first: one cannot add a constraint that it already has from its parent
    def constraints
      @members.reverse.flat_map do |member|
        member.table[:constraints].select { |constraint| detached_constraint?(member.owner, constraint) }.map do |constraint|
          { key: CreationOrder.check_key(member.owner, constraint[:name]), needs: [], owner: member.owner, table: member.name,
            constraint: constraint[:name], definition: constraint[:definition] }
        end
      end
    end

    # An inheritance child lists the columns of its own, and in :column_settings what it changes about the others
    def column_names(member)
      member.table[:columns].pluck(:name) | Array(member.table[:column_settings]).pluck(:column)
    end

    def default_of(member, column)
      key = [member.name, column]
      @defaults.fetch(key) { @defaults[key] = find_default(member, column) }
    end

    def find_default(member, column)
      setting = Array(member.table[:column_settings]).find { |candidate| candidate[:column] == column && candidate.key?(:default) }
      return setting[:default] if setting

      listed = member.table[:columns].find { |candidate| candidate[:name] == column }
      return listed[:default] if listed

      member.parents.filter_map { |parent| default_of(@by_name[parent], column) if @by_name.key?(parent) }.first
    end

    # @return [Array<Member>] In the order of the tables
    def with_descendants(members)
      members.flat_map { |member| [member, *descendants(member)] }.uniq(&:name).sort_by { |member| @positions.fetch(member.name) }
    end

    # @return [Array<Member>] Partitions and children at any depth
    def descendants(member)
      found = @children[member.name].dup
      seen = found.to_set(&:name)
      # Grows while it is iterated
      found.each { |child| found.concat(@children[child.name].select { |following| seen.add?(following.name) }) }
    end
  end
end
