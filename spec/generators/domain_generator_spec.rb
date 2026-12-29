# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::DomainGenerator do
  include_context 'with a generator'

  describe '#generate' do
    context 'when domain has no constraint' do
      it 'generates CREATE DOMAIN statement' do
        domain = {
          name: 'positive_integer',
          schema: 'public',
          base_type: 'integer',
          constraints: []
        }
        result = generator.generate(domain)

        expect(result).to eq('CREATE DOMAIN "positive_integer" AS integer;')
      end
    end

    context 'when domain has constraint' do
      it 'generates CREATE DOMAIN with constraint' do
        domain = {
          name: 'email',
          schema: 'public',
          base_type: 'character varying(255)',
          constraints: [
            { name: 'email_check', definition: "CHECK ((VALUE ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Z|a-z]{2,}$'::text))" }
          ]
        }
        result = generator.generate(domain)

        expect(result).to eq(
          'CREATE DOMAIN "email" AS character varying(255) CONSTRAINT "email_check" ' \
          "CHECK ((VALUE ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Z|a-z]{2,}$'::text));"
        )
      end
    end

    context 'when domain is in custom schema' do
      it 'generates with schema prefix' do
        domain = {
          name: 'positive_number',
          schema: 'custom',
          base_type: 'numeric',
          constraints: [{ name: 'positive_number_check', definition: 'CHECK ((VALUE > (0)::numeric))' }]
        }
        result = generator.generate(domain)

        expect(result).to eq(
          'CREATE DOMAIN "custom"."positive_number" AS numeric CONSTRAINT "positive_number_check" CHECK ((VALUE > (0)::numeric));'
        )
      end
    end

    context 'when domain has a default, NOT NULL and several constraints' do
      it 'keeps every part in order' do
        domain = {
          name: 'email',
          schema: 'public',
          base_type: 'text',
          default: "'nobody@example.com'::text",
          not_null: true,
          constraints: [
            { name: 'email_has_at', definition: "CHECK ((VALUE ~ '@'::text))" },
            { name: 'email_not_blank', definition: "CHECK ((VALUE <> ''::text))" }
          ]
        }
        result = generator.generate(domain)

        expect(result).to eq(
          "CREATE DOMAIN \"email\" AS text DEFAULT 'nobody@example.com'::text NOT NULL " \
          "CONSTRAINT \"email_has_at\" CHECK ((VALUE ~ '@'::text)) " \
          "CONSTRAINT \"email_not_blank\" CHECK ((VALUE <> ''::text));"
        )
      end
    end

    context 'when domain has a collation and a named NOT NULL constraint' do
      it 'writes the collation before the default and names the constraint' do
        domain = { name: 'email', schema: 'public', base_type: 'text', collation: '"C"', default: "''::text",
                   not_null: true, not_null_constraint: 'Email given', constraints: [] }

        expect(generator.generate(domain)).to eq(
          %(CREATE DOMAIN "email" AS text COLLATE "C" DEFAULT ''::text CONSTRAINT "Email given" NOT NULL;)
        )
      end
    end

    context 'when a constraint is not validated' do
      it 'adds it with ALTER DOMAIN, since CREATE DOMAIN rejects NOT VALID' do
        domain = {
          name: 'Code', schema: 'app', base_type: 'integer',
          constraints: [
            { name: 'big', definition: 'CHECK ((VALUE > 9)) NOT VALID', validated: false },
            { name: 'positive', definition: 'CHECK ((VALUE > 0))', validated: true }
          ]
        }

        expect(generator.generate(domain)).to eq(<<~SQL.chomp)
          CREATE DOMAIN "app"."Code" AS integer CONSTRAINT "positive" CHECK ((VALUE > 0));
          ALTER DOMAIN "app"."Code" ADD CONSTRAINT "big" CHECK ((VALUE > 9)) NOT VALID;
        SQL
      end

      it 'qualifies the domain, which could be named like a built-in type' do
        domain = { name: 'date', schema: 'public', base_type: 'integer',
                   constraints: [{ name: 'positive', definition: 'CHECK ((VALUE > 0)) NOT VALID', validated: false }] }

        expect(generator.generate(domain)).to eq(<<~SQL.chomp)
          CREATE DOMAIN "date" AS integer;
          ALTER DOMAIN "public"."date" ADD CONSTRAINT "positive" CHECK ((VALUE > 0)) NOT VALID;
        SQL
      end
    end

    context 'when its base type has a default and the domain has none' do
      it 'drops the default that CREATE DOMAIN copies' do
        domain = { name: 'code', schema: 'public', base_type: 'other_code', copies_default: true,
                   constraints: [{ name: 'short', definition: 'CHECK (short(VALUE)) NOT VALID', validated: false }] }

        expect(generator.generate(domain)).to eq(<<~SQL.chomp)
          CREATE DOMAIN "code" AS other_code;
          ALTER DOMAIN "public"."code" DROP DEFAULT;
          ALTER DOMAIN "public"."code" ADD CONSTRAINT "short" CHECK (short(VALUE)) NOT VALID;
        SQL
      end
    end

    context 'when an earlier statement creates the domain' do
      it 'sets the default' do
        domain = { schema: 'public', name: 'code', type: 'domain', exists: true, default: 'next_code()', constraints: [] }

        expect(generator.generate(domain)).to eq('ALTER DOMAIN "public"."code" SET DEFAULT next_code();')
      end

      it 'only adds the constraints when there is no default' do
        domain = { name: 'code', schema: 'public', base_type: 'text', not_null: true, exists: true,
                   constraints: [
                     { name: 'known', definition: 'CHECK (known(VALUE))', validated: true },
                     { name: 'short', definition: 'CHECK (short(VALUE)) NOT VALID', validated: false }
                   ] }

        expect(generator.generate(domain)).to eq(<<~SQL.chomp)
          ALTER DOMAIN "public"."code" ADD CONSTRAINT "known" CHECK (known(VALUE));
          ALTER DOMAIN "public"."code" ADD CONSTRAINT "short" CHECK (short(VALUE)) NOT VALID;
        SQL
      end
    end
  end
end
