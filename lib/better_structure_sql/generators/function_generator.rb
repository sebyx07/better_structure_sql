# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE FUNCTION, CREATE PROCEDURE and CREATE AGGREGATE statements
    class FunctionGenerator < Base
      # CREATE AGGREGATE options in the order they are written
      AGGREGATE_OPTIONS = %i[
        sfunc stype sspace finalfunc finalfunc_extra finalfunc_modify combinefunc serialfunc deserialfunc initcond
        msfunc minvfunc mstype msspace mfinalfunc mfinalfunc_extra mfinalfunc_modify minitcond
        sortop parallel support hypothetical
      ].freeze
      LITERAL_OPTIONS = %i[initcond minitcond].freeze

      private_constant :AGGREGATE_OPTIONS, :LITERAL_OPTIONS

      # Generates the statement creating a routine
      #
      # @param function [Hash] Function metadata with :definition, or :aggregate for an aggregate
      # @return [String] SQL statement
      def generate(function)
        return aggregate_statement(function[:aggregate]) if function[:aggregate]

        # pg_get_functiondef leaves the terminator out; MySQL definitions arrive complete
        definition = function[:definition].strip
        definition.end_with?(';') ? definition : "#{definition};"
      end

      private

      def aggregate_statement(aggregate)
        options = AGGREGATE_OPTIONS.filter_map { |option| aggregate_option(option, aggregate[option]) }

        "CREATE OR REPLACE AGGREGATE #{aggregate[:signature]} (\n  #{options.join(",\n  ")}\n);"
      end

      def aggregate_option(option, value)
        return if value.nil?

        name = option.to_s.upcase
        return name if value == true

        "#{name} = #{LITERAL_OPTIONS.include?(option) ? "'#{value.gsub("'", "''")}'" : value}"
      end
    end
  end
end
