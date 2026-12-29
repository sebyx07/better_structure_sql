# frozen_string_literal: true

# Creates the objects of a dump, as far as their order matters: raises when something is missing and
# hands defaults and checks down to partitions and inheritance children the way PostgreSQL does.
#
# Objects are hashes with :key and :needs (dependency keys). Tables and views look like those of the adapter,
# with one column "v"; a default or check definition that starts with "function:" is the key of a function.
class SimulatedDatabase
  # Something an object needs does not exist yet, or a check exists already
  class Error < StandardError; end

  attr_reader :keys, :defaults, :checks, :domain_defaults, :domain_checks

  def initialize
    @keys = Set.new
    @defaults = {}
    @checks = {}
    @domain_defaults = {}
    @domain_checks = {}
    @children = Hash.new { |hash, name| hash[name] = [] }
  end

  def execute(object)
    return alter(object) if object.key?(:owner)
    return change_domain(object) if object[:type] == 'domain' && object[:exists]
    return give_view_default(object) unless object.key?(:key)

    exist!(object[:key], *object[:needs])
    @keys << object[:key]
    case object[:kind]
    when :table then create_table(object, object[:inherits])
    when :domain
      @domain_defaults[object[:name]] = nil
      @domain_checks[object[:name]] = Set.new
      # A CREATE DOMAIN with a default or check that names the domain fails
      change_domain(object, @keys - [object[:key]])
    when :view
      @defaults[object[:name]] = nil
      give_view_default(object)
    end
  end

  private

  def change_domain(domain, existing = @keys)
    if domain[:default]
      raise Error, "#{domain[:name]} needs #{domain[:default]}" unless existing.include?(domain[:default]) && @domain_defaults.key?(domain[:name])

      @domain_defaults[domain[:name]] = domain[:default]
    end
    domain[:constraints].each do |check|
      raise Error, "#{check[:name]} needs #{check[:definition]}" unless existing.include?(check[:definition]) && @domain_checks.key?(domain[:name])

      @domain_checks[domain[:name]] << check[:name]
    end
  end

  # Of a view that was created before, in the same statement or in an earlier one
  def give_view_default(view)
    default = view[:column_defaults]&.first&.fetch(:default) or return
    exist!("default of #{view[:name]}", "relation:#{view[:name]}", default)
    @defaults[view[:name]] = default
  end

  def create_table(table, parents)
    name = table[:name]
    parents.each { |parent| @children[parent] << name }
    column = table[:columns].find { |candidate| candidate[:name] == 'v' }
    listed = column[:default] if column
    inherited = parents.filter_map { |parent| @defaults.fetch(parent) }.first
    override = table[:column_settings].find { |setting| setting.key?(:default) }
    exist!(name, listed, override&.fetch(:default), *table[:constraints].pluck(:definition))

    @defaults[name] = table[:attached] ? listed : (listed || inherited)
    @defaults[name] = override[:default] if override
    attach_checks(table, parents)
    table[:partitions].each { |partition| create_table(partition, [name]) }
  end

  def attach_checks(table, parents)
    own = table[:constraints].pluck(:name)
    inherited = parents.flat_map { |parent| @checks.fetch(parent) }
    raise Error, "#{table[:name]} lacks a check of its parent" if table[:attached] && (inherited - own).any?

    @checks[table[:name]] = own | inherited
  end

  # ALTER TABLE reaches everything below the table
  def alter(part)
    exist!(part[:key], part[:default], part[:definition])
    raise Error, "#{part[:table]} does not exist" unless @defaults.key?(part[:table])
    raise Error, "#{part[:table]} has #{part[:constraint]} already" if @checks[part[:table]].include?(part[:constraint])

    family = [part[:table]]
    # Grows while it is iterated
    family.each do |name|
      family.concat(@children[name])
      part[:constraint] ? @checks[name] |= [part[:constraint]] : @defaults[name] = part[:default]
    end
  end

  def exist!(object, *needs)
    missing = needs.compact.select { |need| need.include?(':') } - @keys.to_a
    raise Error, "#{object} needs #{missing.join(', ')}" if missing.any?
  end
end
