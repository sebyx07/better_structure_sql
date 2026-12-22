# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::TypeGenerator do
  include_context 'with a generator'

  describe '#generate' do
    it 'quotes the enum name and escapes values, keeping their order' do
      type = { name: 'OrderStatus', schema: 'public', type: 'enum', values: ['pending', "it's shipped", 'done'] }

      expect(generator.generate(type)).to eq(%(CREATE TYPE "OrderStatus" AS ENUM ('pending', 'it''s shipped', 'done');))
    end

    it 'quotes composite attribute names' do
      type = { name: 'address', schema: 'public', type: 'composite',
               attributes: [{ name: 'Street', type: 'character varying(120)' }, { name: 'zip', type: 'character(5)' }] }

      expect(generator.generate(type)).to eq('CREATE TYPE "address" AS ("Street" character varying(120), "zip" character(5));')
    end

    it 'renders attribute collations that differ from the default of the type' do
      type = { name: 'contact', schema: 'public', type: 'composite',
               attributes: [{ name: 'name', type: 'text', collation: nil }, { name: 'email', type: 'text', collation: 'app."Any Case"' }] }

      expect(generator.generate(type)).to eq('CREATE TYPE "contact" AS ("name" text, "email" text COLLATE app."Any Case");')
    end

    it 'renders an enum without labels and a composite without attributes' do
      expect(generator.generate({ name: 'nothing', schema: 'public', type: 'enum', values: [] })).to eq('CREATE TYPE "nothing" AS ENUM ();')
      expect(generator.generate({ name: 'nothing', schema: 'public', type: 'composite', attributes: [] })).to eq('CREATE TYPE "nothing" AS ();')
    end

    it 'keeps backslashes and double quotes of enum labels as they are' do
      type = { name: 'path', schema: 'public', type: 'enum', values: ['a\b', 'say "hi"', ''] }

      expect(generator.generate(type)).to eq(%q(CREATE TYPE "path" AS ENUM ('a\b', 'say "hi"', '');))
    end

    it 'renders range types with optional settings' do
      type = { name: 'float_range', schema: 'public', type: 'range', subtype: 'double precision',
               subtype_opclass: nil, collation: nil, canonical: nil, subtype_diff: 'float8mi' }

      expect(generator.generate(type)).to eq(
        'CREATE TYPE "float_range" AS RANGE (SUBTYPE = double precision, SUBTYPE_DIFF = float8mi);'
      )
    end

    it 'renders every setting of a range type' do
      type = { name: 'title_range', schema: 'public', type: 'range', subtype: 'text', subtype_opclass: 'app.title_ops',
               collation: '"C"', canonical: 'title_canonical', subtype_diff: 'title_diff', multirange_type_name: '"Titles"' }

      expect(generator.generate(type)).to eq(
        'CREATE TYPE "title_range" AS RANGE (SUBTYPE = text, SUBTYPE_OPCLASS = app.title_ops, COLLATION = "C", ' \
        'CANONICAL = title_canonical, SUBTYPE_DIFF = title_diff, MULTIRANGE_TYPE_NAME = "Titles");'
      )
    end

    it 'delegates domains to the domain generator' do
      type = { name: 'positive_int', schema: 'public', type: 'domain', base_type: 'integer',
               constraints: [{ name: 'positive_int_check', definition: 'CHECK ((VALUE > 0))' }] }

      expect(generator.generate(type)).to eq(
        'CREATE DOMAIN "positive_int" AS integer CONSTRAINT "positive_int_check" CHECK ((VALUE > 0));'
      )
    end

    it 'schema-qualifies types outside public' do
      type = { name: 'mood', schema: 'app', type: 'enum', values: %w[happy] }

      expect(generator.generate(type)).to eq(%(CREATE TYPE "app"."mood" AS ENUM ('happy');))
    end

    it 'raises on an unknown kind of type instead of leaving it out of the dump' do
      expect { generator.generate({ name: 'x', schema: 'public', type: 'base' }) }.to raise_error(
        BetterStructureSql::GenerationError, 'Cannot dump type "x": unknown kind of type "base"'
      )
    end
  end
end
