# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::DatabaseVersion do
  let(:connection) { instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter, adapter_name: 'PostgreSQL') }

  it 'reads the version of the server behind the connection' do
    allow(connection).to receive(:select_value).with('SELECT version()')
                                               .and_return('PostgreSQL 14.5 (Ubuntu 14.5-1.pgdg20.04+1) on x86_64-pc-linux-gnu')

    expect(described_class.detect(connection)).to eq('14.5')
  end

  it 'still answers to its old name, PgVersion' do
    allow(connection).to receive(:select_value).and_return('PostgreSQL 17.2')

    expect(BetterStructureSql::PgVersion.detect(connection)).to eq('17.2')
  end
end
