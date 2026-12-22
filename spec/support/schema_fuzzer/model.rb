# frozen_string_literal: true

module SchemaFuzzer
  # One DDL statement: head, comma-separated parts the shrinker may drop, tail
  #
  # judged: only its meaning is checked. A reload changes the spelling, which is a known limit.
  Statement = Data.define(:head, :parts, :tail, :judged) do
    def initialize(head:, parts: [], tail: '', judged: false) = super

    def to_s = "#{head}#{parts.join(",\n  ")}#{tail}"
  end

  # What a generator remembers of the objects it created, to refer to them later
  #
  # family: key of PostgresqlTypes::TYPES or a CustomType; generated: false, :stored or :virtual
  Column = Struct.new(:name, :type, :family, :generated)
  # partitioning: strategy, key column and used bounds of a partitioned table
  Relation = Struct.new(:name, :kind, :columns, :keys, :partitioning)
  Routine = Struct.new(:name, :kind, :call)
  CustomType = Struct.new(:name, :family, :literals)
end
