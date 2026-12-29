# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    # Catalog queries of the PostgreSQL adapter, one module per object type
    module Postgresql
      # Schema whose objects are dumped. Extensions may live in any schema.
      DUMPED_SCHEMA = 'public'

      # SQL fragments shared by the catalog queries
      module Catalog
        private

        # SQL condition excluding objects owned by an extension
        #
        # @param oid_column [String] Column holding the oid of the object
        # @param catalog [String] Catalog the object is in
        # @return [String] SQL condition
        def not_extension_member(oid_column, catalog = 'pg_class')
          <<~SQL.squish
            NOT EXISTS (
              SELECT 1 FROM pg_depend ext
              WHERE ext.classid = '#{catalog}'::regclass AND ext.objid = #{oid_column} AND ext.deptype = 'e'
            )
          SQL
        end

        # SQL condition: a relation the dump contains, not a foreign or temporary one or one of another schema.
        # Nothing else may change what the dump says about a table.
        #
        # @param relation [String] Alias of pg_class
        # @param relkinds [Array<String>] pg_class relkind codes, by default those of tables
        # @return [String] SQL condition
        def dumped_relation(relation, relkinds = %w[r p])
          kinds = relkinds.map { |kind| "'#{kind}'" }.join(', ')
          "#{relation}.relkind IN (#{kinds}) AND #{relation}.relnamespace = '#{DUMPED_SCHEMA}'::regnamespace AND #{not_extension_member("#{relation}.oid")}"
        end

        # SQL listing oids as an IN list
        #
        # @param oids [Array<Integer>] Object ids
        # @return [String] Comma separated oids
        def oid_list(oids)
          oids.map { |oid| Integer(oid) }.join(', ')
        end
      end
    end
  end
end
