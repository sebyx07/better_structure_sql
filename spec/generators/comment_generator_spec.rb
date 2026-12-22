# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::CommentGenerator do
  include_context 'with a generator'

  describe '#generate' do
    {
      { object_type: :table, object_name: 'Users' } => 'TABLE "Users"',
      { object_type: :column, parent: 'users', object_name: 'select' } => 'COLUMN "users"."select"',
      { object_type: :index, object_name: 'index_users' } => 'INDEX "index_users"',
      { object_type: :view, object_name: 'active_users' } => 'VIEW "active_users"',
      { object_type: :function, object_name: 'add', signature: 'add(a integer, b integer)' } => 'FUNCTION add(a integer, b integer)',
      { object_type: :procedure, object_name: 'reset', signature: 'reset(IN id bigint)' } => 'PROCEDURE reset(IN id bigint)',
      { object_type: :aggregate, object_name: 'total', signature: 'total(*)' } => 'AGGREGATE total(*)',
      { object_type: :type, object_name: 'mood' } => 'TYPE "mood"',
      { object_type: :attribute, parent: 'address', object_name: 'zip' } => 'COLUMN "address"."zip"',
      { object_type: :domain, object_name: 'email' } => 'DOMAIN "email"',
      { object_type: :domain_constraint, parent: 'email', object_name: 'has_at' } => 'CONSTRAINT "has_at" ON DOMAIN "email"',
      { object_type: :sequence, object_name: 'users_id_seq' } => 'SEQUENCE "users_id_seq"',
      { object_type: :constraint, parent: 'users', object_name: 'users_pkey' } => 'CONSTRAINT "users_pkey" ON "users"',
      { object_type: :trigger, parent: 'users', object_name: 'touch' } => 'TRIGGER "touch" ON "users"'
    }.each do |object, target|
      it "comments on a #{object[:object_type]}" do
        expect(generator.generate(object.merge(comment: 'Note'))).to eq("COMMENT ON #{target} IS 'Note';")
      end
    end

    # COMMENT ON TYPE "point" would name pg_catalog.point
    {
      { object_type: :type, object_name: 'point' } => 'TYPE "public"."point"',
      { object_type: :function, object_name: 'lower', signature: 'lower(a text)' } => 'FUNCTION "public".lower(a text)',
      { object_type: :domain_constraint, parent: 'money', object_name: 'positive' } => 'CONSTRAINT "positive" ON DOMAIN "public"."money"',
      { object_type: :column, parent: 'pg_class', object_name: 'id' } => 'COLUMN "public"."pg_class"."id"',
      { object_type: :index, parent: 'users', object_name: 'pg_am' } => 'INDEX "public"."pg_am"'
    }.each do |object, target|
      it "writes the schema of a #{object[:object_type]} whose bare name finds another object" do
        expect(generator.generate(object.merge(schema: 'public', comment: 'Note'))).to eq("COMMENT ON #{target} IS 'Note';")
      end
    end

    it 'keeps names containing dots, quotes and percent signs apart' do
      result = generator.generate(object_type: :column, parent: 'a.b', object_name: 'c."%s', comment: '100% dotted')

      expect(result).to eq(%(COMMENT ON COLUMN "a.b"."c.""%s" IS '100% dotted';))
    end

    it 'doubles quotes and leaves every other character of the text alone' do
      text = "It's C:\\new\n-- not a comment\n\n\n$$ $body$ ; "

      expect(generator.generate(object_type: :table, object_name: 'users', comment: text))
        .to eq("COMMENT ON TABLE \"users\" IS 'It''s C:\\new\n-- not a comment\n\n\n$$ $body$ ; ';")
    end

    it 'rejects an object type it cannot name' do
      expect { generator.generate(object_type: :planet, object_name: 'mars', comment: 'Red') }
        .to raise_error(ArgumentError, 'Unknown object type: planet')
    end
  end
end
