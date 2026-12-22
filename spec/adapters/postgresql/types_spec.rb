# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'
require_relative '../../support/query_log'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Types do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  def server_version
    connection.select_value('SHOW server_version_num').to_i
  end

  def custom_type(name)
    adapter.fetch_custom_types(connection).find { |type| type[:name] == name }
  end

  def count_queries(&) = QueryLog.record(connection, &).size

  # One type of every kind that needs details
  def create_types(suffix)
    connection.execute(<<~SQL)
      CREATE TYPE types_enum_#{suffix} AS ENUM ('a', 'b');
      CREATE TYPE types_composite_#{suffix} AS (a text, b integer);
      CREATE DOMAIN types_domain_#{suffix} AS integer CHECK (VALUE > 0);
      CREATE TYPE types_span_#{suffix} AS RANGE (subtype = integer);
    SQL
  end

  describe '#fetch_custom_types' do
    it 'runs the same number of queries for one type of each kind as for many' do
      create_types('first')
      expect(count_queries { adapter.fetch_custom_types(connection) }).to eq(6)

      20.times { |index| create_types(index) }
      expect(count_queries { adapter.fetch_custom_types(connection) }).to eq(6)
    end

    it 'gives every type its own details' do
      connection.execute(<<~SQL)
        CREATE TYPE types_b_size AS ENUM ('small', 'large');
        ALTER TYPE types_b_size ADD VALUE 'medium' BEFORE 'large';
        CREATE TYPE types_a_size AS ENUM ('it''s', 'back\\slash');
        CREATE TYPE types_c_size AS ENUM ();
        CREATE TYPE types_d_pair AS (size types_b_size, "Name" varchar(5) COLLATE "C");
        CREATE TYPE types_e_none AS ();
      SQL
      types = adapter.fetch_custom_types(connection).select { |type| type[:name].match?(/\Atypes_[a-e]_/) }

      expect(types).to eq([
        { name: 'types_a_size', schema: 'public', type: 'enum', values: ["it's", 'back\\slash'] },
        { name: 'types_b_size', schema: 'public', type: 'enum', values: %w[small medium large] },
        { name: 'types_c_size', schema: 'public', type: 'enum', values: [] },
        { name: 'types_d_pair', schema: 'public', type: 'composite', attributes: [
          { name: 'size', type: 'types_b_size', collation: nil },
          { name: 'Name', type: 'character varying(5)', collation: '"C"' }
        ] },
        { name: 'types_e_none', schema: 'public', type: 'composite', attributes: [] }
      ])
    end

    it 'qualifies types, collations and operator classes of other schemas' do
      connection.execute(<<~SQL)
        CREATE SCHEMA types_other;
        CREATE SCHEMA "types Other";
        CREATE TYPE types_other."Mood" AS ENUM ('happy');
        CREATE COLLATION types_other.exact (locale = 'C');
        CREATE OPERATOR CLASS types_other.text_ops FOR TYPE text USING btree AS
          OPERATOR 1 <, OPERATOR 2 <=, OPERATOR 3 =, OPERATOR 4 >=, OPERATOR 5 >, FUNCTION 1 bttextcmp(text, text);
        CREATE DOMAIN types_mood AS types_other."Mood";
        CREATE DOMAIN types_exact AS text COLLATE types_other.exact;
        CREATE TYPE types_moods AS (moods types_other."Mood"[], label text COLLATE types_other.exact);
        CREATE TYPE types_words AS RANGE (
          subtype = text, subtype_opclass = types_other.text_ops, collation = types_other.exact, multirange_type_name = "types Other"."Many"
        );
      SQL

      expect(custom_type('types_mood')).to include(base_type: 'types_other."Mood"', collation: nil)
      expect(custom_type('types_exact')).to include(base_type: 'text', collation: 'types_other.exact')
      expect(custom_type('types_moods')[:attributes]).to eq([
        { name: 'moods', type: 'types_other."Mood"[]', collation: nil },
        { name: 'label', type: 'text', collation: 'types_other.exact' }
      ])
      expect(custom_type('types_words')).to include(
        subtype_opclass: 'types_other.text_ops', collation: 'types_other.exact', multirange_type_name: '"types Other"."Many"'
      )
    end

    it 'names the multirange only when PostgreSQL would pick another name' do
      connection.execute(<<~SQL)
        CREATE TYPE types_plain AS RANGE (subtype = integer);
        CREATE TYPE types_range_of_range AS RANGE (subtype = integer);
        CREATE TYPE types_named AS RANGE (subtype = integer, multirange_type_name = "Named Many");
      SQL

      expect(custom_type('types_plain')[:multirange_type_name]).to be_nil
      expect(custom_type('types_range_of_range')[:multirange_type_name]).to be_nil
      expect(custom_type('types_named')[:multirange_type_name]).to eq('"Named Many"')
    end

    it 'spells the default and the checks of a domain the way they are printed after a reload' do
      connection.execute('CREATE DOMAIN types_low AS integer DEFAULT -1::integer CHECK (VALUE BETWEEN -1::integer AND 5 AND VALUE <> 3)')

      expect(custom_type('types_low')).to include(
        default: "'-1'::integer",
        constraints: [{ name: 'types_low_check', definition: "CHECK (((VALUE >= '-1'::integer) AND (VALUE <= 5) AND (VALUE <> 3)))", validated: true }]
      )
    end

    it 'reads the default of a domain from its expression, following a renamed function' do
      connection.execute(<<~SQL)
        CREATE FUNCTION types_old_number() RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT 1';
        CREATE DOMAIN types_numbered AS integer DEFAULT types_old_number();
        CREATE DOMAIN types_plain AS integer;
        ALTER FUNCTION types_old_number() RENAME TO types_new_number;
      SQL

      expect(custom_type('types_numbered')[:default]).to eq('types_new_number()')
      expect(custom_type('types_plain')[:default]).to be_nil
    end

    it 'returns domain constraints with their validity, and the name of NOT NULL where the server keeps it' do
      connection.execute(<<~SQL)
        CREATE DOMAIN types_code AS integer CONSTRAINT types_given NOT NULL CONSTRAINT types_small CHECK (VALUE < 9);
        ALTER DOMAIN types_code ADD CONSTRAINT types_positive CHECK (VALUE > 0) NOT VALID;
        CREATE DOMAIN types_required AS integer NOT NULL;
        CREATE DOMAIN types_required_with_a_name_so_long_that_the_constraint_cuts_it AS integer NOT NULL;
      SQL

      expect(custom_type('types_code')).to include(
        not_null: true,
        not_null_constraint: server_version >= 170_000 ? 'types_given' : nil,
        constraints: [
          { name: 'types_positive', definition: 'CHECK ((VALUE > 0)) NOT VALID', validated: false },
          { name: 'types_small', definition: 'CHECK ((VALUE < 9))', validated: true }
        ]
      )
      expect(custom_type('types_required')).to include(not_null: true, not_null_constraint: nil, constraints: [])
      expect(custom_type('types_required_with_a_name_so_long_that_the_constraint_cuts_it')).to include(not_null: true, not_null_constraint: nil)
    end

    it 'spells the IN list of a varchar domain the way PostgreSQL does after a reload' do
      connection.execute("CREATE DOMAIN types_state AS varchar CONSTRAINT types_known CHECK (VALUE IN ('on', 'it''s off'))")
      state = custom_type('types_state')

      expect(state[:constraints].pluck(:definition)).to eq([
        "CHECK (((VALUE)::text = ANY (ARRAY[('on'::character varying)::text, ('it''s off'::character varying)::text])))"
      ])
      connection.execute('DROP DOMAIN types_state')
      connection.execute(BetterStructureSql::Generators::TypeGenerator.new(BetterStructureSql::Configuration.new, adapter).generate(state))
      expect(custom_type('types_state')).to eq(state)
    end

    it 'skips the types PostgreSQL creates along with another object' do
      connection.execute(<<~SQL)
        CREATE TABLE types_rows (id integer);
        CREATE VIEW types_view AS SELECT id FROM types_rows;
        CREATE TYPE types_span AS RANGE (subtype = integer);
      SQL

      expect(adapter.fetch_custom_types(connection).pluck(:name).grep(/types_/)).to eq(%w[types_span])
    end
  end

  describe '#fetch_collations' do
    def collation(name)
      adapter.fetch_collations(connection).find { |candidate| candidate[:name] == name }
    end

    it 'returns ICU and libc collations of the dumped schema, without the library version' do
      connection.execute(<<~SQL)
        CREATE COLLATION types_ci (provider = icu, locale = 'und-u-ks-level2', deterministic = false);
        CREATE COLLATION types_c (locale = 'C');
        CREATE COLLATION types_split (lc_collate = 'C', lc_ctype = 'POSIX');
        COMMENT ON COLLATION types_split IS 'Two settings';
        CREATE SCHEMA types_other;
        CREATE COLLATION types_other.types_hidden (locale = 'C');
      SQL

      expect(adapter.fetch_collations(connection).pluck(:name)).to eq(%w[types_c types_ci types_split])
      expect(collation('types_ci').keys).to eq(%i[name schema provider deterministic locale lc_collate lc_ctype rules comment])
      expect(collation('types_ci')).to include(schema: 'public', provider: 'icu', deterministic: false, locale: 'und-u-ks-level2', rules: nil, comment: nil)
      expect(collation('types_c')).to include(provider: 'libc', deterministic: true, locale: 'C')
      expect(collation('types_split')).to include(provider: 'libc', locale: nil, lc_collate: 'C', lc_ctype: 'POSIX', comment: 'Two settings')
    end

    # pg_import_system_collations adds the locales of other encodings, and here even one of the same name
    it 'leaves out collations of another encoding, which CREATE COLLATION refuses' do
      connection.execute(<<~SQL)
        CREATE COLLATION types_de (locale = 'C');
        UPDATE pg_collation SET collencoding = pg_char_to_encoding('LATIN1'), collcollate = 'de_DE', collctype = 'de_DE' WHERE collname = 'types_de';
        CREATE COLLATION types_utf8 (locale = 'C');
        UPDATE pg_collation SET collencoding = pg_char_to_encoding('UTF8') WHERE collname = 'types_utf8';
      SQL

      expect(adapter.fetch_collations(connection).pluck(:name)).to eq(%w[types_utf8])
    end

    it 'returns tailoring rules and builtin collations' do
      skip 'requires PostgreSQL 17' if server_version < 170_000
      connection.execute(<<~SQL)
        CREATE COLLATION types_ruled (provider = icu, locale = 'und', rules = '& a < b');
        CREATE COLLATION types_builtin (provider = builtin, locale = 'C.UTF-8');
      SQL

      expect(collation('types_ruled')).to include(provider: 'icu', locale: 'und', rules: '& a < b')
      expect(collation('types_builtin')).to include(provider: 'builtin', locale: 'C.UTF-8', rules: nil)
    end
  end
end
