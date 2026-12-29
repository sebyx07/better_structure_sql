# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::FunctionGenerator do
  include_context 'with a generator'

  describe '#generate' do
    it 'terminates the definition from pg_get_functiondef' do
      definition = <<~SQL
        CREATE OR REPLACE FUNCTION public.update_timestamp()
         RETURNS trigger
         LANGUAGE plpgsql
        AS $function$
        BEGIN
          NEW.updated_at = NOW();
          RETURN NEW;
        END;
        $function$
      SQL

      expect(generator.generate(name: 'update_timestamp', schema: 'public', definition:)).to eq("#{definition.strip};")
    end

    it 'terminates a BEGIN ATOMIC body after its END' do
      definition = "CREATE OR REPLACE FUNCTION public.one()\n RETURNS integer\n LANGUAGE sql\nBEGIN ATOMIC\n SELECT 1;\nEND\n"

      expect(generator.generate(name: 'one', schema: 'public', definition:)).to eq("#{definition.strip};")
    end

    it 'leaves a complete MySQL definition alone, session settings and body included' do
      definition = "SET @saved_sql_mode = @@sql_mode, sql_mode = 'ANSI_QUOTES';\nCREATE PROCEDURE `bump`()\nBEGIN\n  " \
                   "SELECT 'CREATE DEFINER=`root`@`%` PROCEDURE';\nEND;\nSET sql_mode = @saved_sql_mode;"

      expect(generator.generate(name: 'bump', schema: 'public', definition:)).to eq(definition)
    end

    it 'does not touch text in a body that looks like a MySQL DEFINER clause' do
      definition = "CREATE OR REPLACE FUNCTION public.sample()\n RETURNS text\n LANGUAGE sql\n" \
                   "AS $function$ SELECT 'CREATE DEFINER=`root`@`localhost` PROCEDURE' $function$\n"

      expect(generator.generate(name: 'sample', schema: 'public', definition:)).to eq("#{definition.strip};")
    end

    it 'generates an aggregate from its options' do
      aggregate = { signature: 'public.total(integer)', sfunc: 'pg_catalog.int4pl', stype: 'integer', initcond: '0' }

      expect(generator.generate(name: 'total', schema: 'public', aggregate:)).to eq(<<~SQL.strip)
        CREATE OR REPLACE AGGREGATE public.total(integer) (
          SFUNC = pg_catalog.int4pl,
          STYPE = integer,
          INITCOND = '0'
        );
      SQL
    end

    it 'generates every aggregate option in a fixed order, quoting the initial conditions' do
      aggregate = {
        signature: 'public.everything("any")', hypothetical: true, support: 'public.su', parallel: 'SAFE', sortop: 'OPERATOR(pg_catalog.>)',
        minitcond: 'it\'s\\', mfinalfunc_modify: 'READ_WRITE', mfinalfunc_extra: true, mfinalfunc: 'public.mf', msspace: 32,
        mstype: 'text', minvfunc: 'public.mi', msfunc: 'public.ms', initcond: '', deserialfunc: 'public.de', serialfunc: 'public.se',
        combinefunc: 'public.co', finalfunc_modify: 'SHAREABLE', finalfunc_extra: true, finalfunc: 'public.f', sspace: 64,
        stype: 'text', sfunc: 'public.s'
      }

      expect(generator.generate(name: 'everything', schema: 'public', aggregate:)).to eq(<<~'SQL'.strip)
        CREATE OR REPLACE AGGREGATE public.everything("any") (
          SFUNC = public.s,
          STYPE = text,
          SSPACE = 64,
          FINALFUNC = public.f,
          FINALFUNC_EXTRA,
          FINALFUNC_MODIFY = SHAREABLE,
          COMBINEFUNC = public.co,
          SERIALFUNC = public.se,
          DESERIALFUNC = public.de,
          INITCOND = '',
          MSFUNC = public.ms,
          MINVFUNC = public.mi,
          MSTYPE = text,
          MSSPACE = 32,
          MFINALFUNC = public.mf,
          MFINALFUNC_EXTRA,
          MFINALFUNC_MODIFY = READ_WRITE,
          MINITCOND = 'it''s\',
          SORTOP = OPERATOR(pg_catalog.>),
          PARALLEL = SAFE,
          SUPPORT = public.su,
          HYPOTHETICAL
        );
      SQL
    end
  end
end
