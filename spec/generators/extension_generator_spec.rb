# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::ExtensionGenerator do
  include_context 'with a generator'

  describe '#generate' do
    context 'when extension is in public schema' do
      it 'generates CREATE EXTENSION without schema clause' do
        extension = { name: 'pgcrypto', version: '1.3', schema: 'public' }
        result = generator.generate(extension)

        expect(result).to eq('CREATE EXTENSION IF NOT EXISTS pgcrypto;')
      end
    end

    context 'when extension is in custom schema' do
      it 'generates CREATE EXTENSION with schema clause' do
        extension = { name: 'uuid-ossp', version: '1.1', schema: 'extensions' }
        result = generator.generate(extension)

        expect(result).to eq(
          "CREATE SCHEMA IF NOT EXISTS \"extensions\";\nCREATE EXTENSION IF NOT EXISTS \"uuid-ossp\" WITH SCHEMA \"extensions\";"
        )
      end
    end

    context 'when extension is in pg_catalog' do
      it 'does not create the schema, whose name CREATE SCHEMA rejects' do
        extension = { name: 'plperl', version: '1.0', schema: 'pg_catalog' }
        result = generator.generate(extension)

        expect(result).to eq('CREATE EXTENSION IF NOT EXISTS plperl WITH SCHEMA "pg_catalog";')
      end
    end

    it 'quotes every name that is not a plain lower-case identifier' do
      names = %w[pg_trgm uuid-ossp PLV8 vendor@audit 3d]
      statements = names.map { |name| generator.generate({ name:, version: '1.0', schema: 'public' }) }

      expect(statements).to eq([
        'CREATE EXTENSION IF NOT EXISTS pg_trgm;',
        'CREATE EXTENSION IF NOT EXISTS "uuid-ossp";',
        'CREATE EXTENSION IF NOT EXISTS "PLV8";',
        'CREATE EXTENSION IF NOT EXISTS "vendor@audit";',
        'CREATE EXTENSION IF NOT EXISTS "3d";'
      ])
    end
  end
end
