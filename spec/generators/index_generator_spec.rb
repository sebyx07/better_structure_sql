# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::IndexGenerator do
  include_context 'with a generator'

  describe '#generate' do
    context 'when index definition has semicolon' do
      it 'returns definition as-is' do
        index = {
          schema: 'public',
          table: 'users',
          name: 'index_users_on_email',
          definition: 'CREATE INDEX index_users_on_email ON public.users USING btree (email);'
        }

        result = generator.generate(index)

        expect(result).to eq('CREATE INDEX index_users_on_email ON public.users USING btree (email);')
      end
    end

    context 'when index definition lacks semicolon' do
      it 'adds semicolon' do
        index = {
          schema: 'public',
          table: 'users',
          name: 'index_users_on_email',
          definition: 'CREATE INDEX index_users_on_email ON public.users USING btree (email)'
        }

        result = generator.generate(index)

        expect(result).to eq('CREATE INDEX index_users_on_email ON public.users USING btree (email);')
      end
    end

    context 'with unique index' do
      it 'preserves UNIQUE keyword' do
        index = {
          schema: 'public',
          table: 'users',
          name: 'index_users_on_username',
          definition: 'CREATE UNIQUE INDEX index_users_on_username ON public.users USING btree (username)'
        }

        result = generator.generate(index)

        expect(result).to eq('CREATE UNIQUE INDEX index_users_on_username ON public.users USING btree (username);')
      end
    end

    context 'with partial index' do
      it 'preserves WHERE clause' do
        index = {
          schema: 'public',
          table: 'users',
          name: 'index_active_users',
          definition: 'CREATE INDEX index_active_users ON public.users USING btree (email) WHERE (deleted_at IS NULL)'
        }

        result = generator.generate(index)

        expect(result).to eq('CREATE INDEX index_active_users ON public.users USING btree (email) WHERE (deleted_at IS NULL);')
      end
    end

    it 'sets the statistics targets of index expressions' do
      index = { name: 'users "names"', definition: 'CREATE INDEX "users ""names""" ON public.users USING btree (lower(a), lower(b))',
                statistics_targets: { '1' => 0, '2' => 500 } }

      expect(generator.generate(index)).to eq(<<~SQL.chomp)
        CREATE INDEX "users ""names""" ON public.users USING btree (lower(a), lower(b));
        ALTER INDEX "users ""names""" ALTER COLUMN 1 SET STATISTICS 0;
        ALTER INDEX "users ""names""" ALTER COLUMN 2 SET STATISTICS 500;
      SQL
    end

    it 'creates and attaches the indexes of partitions, from the lowest level up' do
      low = { name: 'low', definition: 'CREATE INDEX low ON public.y24_low USING btree (id)' }
      y24 = { name: 'y24', definition: 'CREATE INDEX y24 ON ONLY public.y24 USING btree (id)', partitions: [low] }
      from_constraint = { name: 'y25_pkey', definition: nil, partitions: [] }
      index = { name: 'top', definition: 'CREATE INDEX top ON ONLY public.years USING btree (id)', partitions: [y24, from_constraint] }

      expect(generator.generate(index)).to eq(<<~SQL.chomp)
        CREATE INDEX top ON ONLY public.years USING btree (id);
        CREATE INDEX y24 ON ONLY public.y24 USING btree (id);
        CREATE INDEX low ON public.y24_low USING btree (id);
        ALTER INDEX "y24" ATTACH PARTITION "low";
        ALTER INDEX "top" ATTACH PARTITION "y24";
        ALTER INDEX "top" ATTACH PARTITION "y25_pkey";
      SQL
    end

    context 'with a comment in a MySQL definition' do
      let(:adapter) { BetterStructureSql::Adapters::MysqlAdapter.new(nil) }
      let(:index)   { { name: 'i', definition: "CREATE INDEX `i` ON `t` (`a`) COMMENT 'it''s'" } }

      it 'keeps the comment' do
        expect(generator.generate(index)).to eq("CREATE INDEX `i` ON `t` (`a`) COMMENT 'it''s';")
      end

      it 'removes the comment when comments are not included' do
        config.include_comments = false

        expect(generator.generate(index)).to eq('CREATE INDEX `i` ON `t` (`a`);')
      end
    end
  end
end
