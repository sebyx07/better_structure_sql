# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE EVENT statements for MySQL
    class EventGenerator < Base
      # @param event [Hash] Event with :definition, its complete statements
      # @return [String] SQL statements
      def generate(event)
        event.fetch(:definition)
      end
    end
  end
end
