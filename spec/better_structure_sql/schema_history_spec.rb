# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::SchemaHistory do
  # Stored oldest first, one day apart
  def store(*contents, format_type: 'sql')
    @day ||= Time.utc(2026, 1, 1)
    contents.map do |content|
      version = BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type:, pg_version: '17.0')
      version.update!(created_at: @day += 1.day)
      version
    end
  end

  def summary(history)
    history.entries.map { |entry| [entry.version_id, entry.change.action, entry.change.object_type, entry.change.name] }
  end

  let(:users)         { 'CREATE TABLE "users" (id bigint);' }
  let(:changed_users) { 'CREATE TABLE "users" (id bigint, name text);' }
  let(:posts)         { 'CREATE TABLE "posts" (id bigint);' }

  it 'lists the versions an object was added, changed and removed in, newest first' do
    versions = store(posts, "#{posts}\n#{users}", "#{posts}\n#{changed_users}", "-- moved\n#{changed_users}\n#{posts}", posts)
    history = described_class.new('users')

    expect(summary(history)).to eq(
      [
        [versions[4].id, :removed, 'table', 'users'],
        [versions[2].id, :changed, 'table', 'users'],
        [versions[1].id, :added, 'table', 'users']
      ]
    )
    expect(history.entries.map(&:created_at)).to eq(versions.values_at(4, 2, 1).map(&:created_at))
    expect(history.entries[1].change).to have_attributes(old_sql: users, new_sql: changed_users)
    expect(history).not_to be_in_oldest_version
  end

  it 'does not claim that the oldest stored version added what it holds' do
    store(users, "#{users}\n#{posts}")
    history = described_class.new('users')

    expect(history.entries).to eq([])
    expect(history).to be_in_oldest_version
  end

  it 'has nothing to say about an object no version holds, or without versions' do
    expect(described_class.new('users').entries).to eq([])
    expect(described_class.new('users')).not_to be_in_oldest_version

    store(posts, users)
    expect(described_class.new('user').entries).to eq([])
  end

  it 'looks at the given object type, or at any with nil' do
    comment = 'COMMENT ON TABLE "users" IS \'people\';'
    first, second = store(posts, "#{users}\nCREATE VIEW users_view AS SELECT 1;\nCREATE INDEX users ON posts (id);\n#{comment}")

    expect(first.id).to be < second.id
    expect(summary(described_class.new('users_view', object_type: 'view'))).to eq([[second.id, :added, 'view', 'users_view']])
    expect(summary(described_class.new('users_view'))).to eq([])
    expect(summary(described_class.new('users', object_type: nil))).to eq([[second.id, :added, 'index', 'users on posts'], [second.id, :added, 'table', 'users']])
    expect(summary(described_class.new('table users', object_type: 'comment'))).to eq([[second.id, :added, 'comment', 'table users']])
  end

  it 'finds a MySQL routine together with its session settings' do
    adapter = instance_double(BetterStructureSql::Adapters::BaseAdapter, dialect: :mysql)
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).and_return(adapter)
    routine = ->(mode) { "SET @saved_sql_mode = @@sql_mode, sql_mode = '#{mode}';\nCREATE PROCEDURE `p`() SELECT 1;\nSET sql_mode = @saved_sql_mode;" }
    versions = store(routine['ANSI'], routine['TRADITIONAL'])

    expect(summary(described_class.new('p', object_type: 'procedure'))).to eq([[versions[1].id, :changed, 'procedure', 'p']])
  end

  it 'only parses the versions it is given' do
    versions = store(posts, users, changed_users)
    history = described_class.new('users', versions: BetterStructureSql::SchemaVersion.where(id: versions.last(2).map(&:id)))

    expect(summary(history)).to eq([[versions[2].id, :changed, 'table', 'users']])
    expect(history).to be_in_oldest_version
  end

  it 'skips Ruby schemas' do
    first = store(posts).first
    store('ActiveRecord::Schema.define { create_table "users" }', format_type: 'rb')
    last = store(users).first

    expect(first.id).to be < last.id
    expect(summary(described_class.new('users'))).to eq([[last.id, :added, 'table', 'users']])
  end
end
