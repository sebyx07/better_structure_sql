# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates PostgreSQL COMMENT ON statements
    class CommentGenerator < Base
      # Object type => how COMMENT ON names it. Constraints, triggers and columns have no schema of
      # their own: their parent has.
      TARGETS = {
        table: 'TABLE %<schema>s%<name>s',
        column: 'COLUMN %<schema>s%<parent>s.%<name>s',
        index: 'INDEX %<schema>s%<name>s',
        view: 'VIEW %<schema>s%<name>s',
        function: 'FUNCTION %<schema>s%<signature>s',
        procedure: 'PROCEDURE %<schema>s%<signature>s',
        aggregate: 'AGGREGATE %<schema>s%<signature>s',
        type: 'TYPE %<schema>s%<name>s',
        attribute: 'COLUMN %<schema>s%<parent>s.%<name>s',
        domain: 'DOMAIN %<schema>s%<name>s',
        domain_constraint: 'CONSTRAINT %<name>s ON DOMAIN %<schema>s%<parent>s',
        sequence: 'SEQUENCE %<schema>s%<name>s',
        constraint: 'CONSTRAINT %<name>s ON %<schema>s%<parent>s',
        trigger: 'TRIGGER %<name>s ON %<schema>s%<parent>s'
      }.freeze

      # Generates a COMMENT ON statement
      #
      # @param comment [Hash] Comment with :object_type (a key of {TARGETS}), :object_name, :comment, and what
      #   the type needs of :parent (the table, composite type or domain the object is part of) and
      #   :signature (quoted name and argument types of a routine, e.g. "add(a integer, b integer)").
      #   :schema is set when the bare name would find another object
      # @return [String] SQL statement
      # @raise [ArgumentError] If the object type is unknown
      def generate(comment)
        target = TARGETS.fetch(comment[:object_type]) { |type| raise ArgumentError, "Unknown object type: #{type}" }
        target = format(target, name: quote_identifier(comment[:object_name]), parent: quote_identifier(comment[:parent]),
                                signature: comment[:signature], schema: ("#{quote_identifier(comment[:schema])}." if comment[:schema]))

        "COMMENT ON #{target} IS '#{comment[:comment].gsub("'", "''")}';"
      end
    end
  end
end
