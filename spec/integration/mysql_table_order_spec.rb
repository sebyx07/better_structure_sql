# frozen_string_literal: true

require 'rails_helper'

class TableOrderSpecRecord < ActiveRecord::Base
  self.abstract_class = true
end

# BSS_MYSQL_URL=mysql2://root:root@127.0.0.1:3306, with DB_ADAPTER=mysql2 and BUNDLE_GEMFILE=gemfiles/matrix.gemfile.
# MariaDB lists its tables in another order than MySQL: case is ignored, and "_" comes after the letters.
RSpec.describe 'The order of the tables on MySQL and MariaDB' do
  let(:connection) { TableOrderSpecRecord.connection }
  let(:database)   { "bss_table_order_#{SecureRandom.hex(4)}" }

  before do
    skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?

    TableOrderSpecRecord.establish_connection(ENV.fetch('BSS_MYSQL_URL'))
    connection.execute("CREATE DATABASE #{database}")
    connection.execute("USE #{database}")
  end

  after do
    connection.execute("DROP DATABASE #{database}") if ENV['BSS_MYSQL_URL'].present?
    TableOrderSpecRecord.remove_connection
  end

  it 'is by name, whatever sort_tables says' do
    %w[usersb users_a user_z articles article_tags].each { |name| connection.execute("CREATE TABLE #{name} (id int PRIMARY KEY)") }

    orders = [true, false].map do |sorted|
      Dir.mktmpdir do |directory|
        config = BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(directory, 'structure.sql') }
        config.sort_tables = sorted
        BetterStructureSql::Dumper.new(config, connection).dump(store_version: false).scan(/^CREATE TABLE IF NOT EXISTS `(\w+)`/).flatten
      end
    end

    expect(orders).to eq([%w[article_tags articles user_z users_a usersb]] * 2)
  end
end
