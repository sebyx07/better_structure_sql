# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The SET statements a MySQL dump writes around a statement that needs session settings of its own:
    #
    #   SET @saved_sql_mode = @@sql_mode, sql_mode = '...';
    #   CREATE PROCEDURE ...;
    #   SET sql_mode = @saved_sql_mode;
    #
    # The server stores the settings with the object, so the three belong together. Plain Ruby, like {ObjectKey},
    # which names the object of a joined block.
    module SessionBlock
      OPENING = /\ASET\s+@saved_/i
      # The first statement and the last one of a joined block
      AROUND = /#{OPENING}[^;]*;\s*|(?<=;)\n[^\n]*\z/
      CLOSING = /\ASET\s+\w+\s*=\s*@saved_/i

      # @param sql [String] A joined block, or any other statement
      # @return [String] The statement without the SET around it
      def self.inner(sql)
        sql.match?(OPENING) ? sql.gsub(AROUND, '') : sql
      end

      # @param items [Array] Statements in dump order, in any form
      # @yieldparam item [Object]
      # @yieldreturn [String] SQL text of the item
      # @return [Array<Array>] The items of a block together, every other one alone; a block nothing closes is not one
      def self.group(items)
        groups = []
        block = nil

        items.each do |item|
          text = yield(item)
          if text.match?(OPENING)
            groups.concat(block.zip) if block
            block = [item]
          elsif block.nil?
            groups << [item]
          else
            block << item
            next unless text.match?(CLOSING)

            groups << block
            block = nil
          end
        end
        block ? groups + block.zip : groups
      end
    end
  end
end
