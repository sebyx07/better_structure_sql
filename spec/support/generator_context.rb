# frozen_string_literal: true

require 'better_structure_sql/adapters/postgresql_adapter'
require 'better_structure_sql/adapters/mysql_adapter'
require 'better_structure_sql/adapters/sqlite_adapter'

# The described generator, built as SectionBuilder builds it: with the adapter of the dumped database.
# The adapter needs no connection, a generator only asks it how that database writes SQL.
# Another database: let(:adapter) { BetterStructureSql::Adapters::MysqlAdapter.new(nil) }
RSpec.shared_context 'with a generator' do
  subject(:generator) { described_class.new(config, adapter) }

  let(:config)  { BetterStructureSql::Configuration.new }
  let(:adapter) { BetterStructureSql::Adapters::PostgresqlAdapter.new(nil) }
end
