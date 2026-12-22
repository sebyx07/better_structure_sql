# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::Introspection do
  let(:connection) { instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter) }
  let(:adapter)    { BetterStructureSql::Adapters::BaseAdapter.new(connection) }

  before do
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).with(connection, adapter_override: :auto).and_return(adapter)
  end

  it 'has a method per object type an adapter reads' do
    not_object_types = %i[fetch_dependencies fetch_undumped_objects fetch_hidden_kinds]
    fetchers = BetterStructureSql::Adapters::BaseAdapter.public_instance_methods(false).grep(/\Afetch_/) - not_object_types

    expect(described_class.public_methods(false).grep(/\Afetch_/)).to match_array(fetchers + [:fetch_enums])
  end

  it 'returns what the adapter of the connection finds' do
    allow(adapter).to receive(:fetch_policies).with(connection).and_return([{ table: 'users' }])

    expect(described_class.fetch_policies(connection)).to eq([{ table: 'users' }])
  end

  it 'lets introspection errors propagate' do
    allow(adapter).to receive(:fetch_tables).and_raise(ActiveRecord::StatementInvalid, 'permission denied')

    expect { described_class.fetch_tables(connection) }.to raise_error(ActiveRecord::StatementInvalid, 'permission denied')
  end

  it 'filters enums out of the custom types' do
    allow(adapter).to receive(:fetch_custom_types).and_return([{ name: 'status', type: 'enum' }, { name: 'email', type: 'domain' }])

    expect(described_class.fetch_enums(connection)).to eq([{ name: 'status', type: 'enum' }])
  end
end
