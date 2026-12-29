# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::Configuration do
  subject(:config) { described_class.new }

  describe 'defaults' do
    it 'sets output_path to db/structure.sql' do
      expect(config.output_path).to eq('db/structure.sql')
    end

    it 'sets search_path to default PostgreSQL value' do
      expect(config.search_path).to eq('"$user", public')
    end

    it 'disables replace_default_dump by default' do
      expect(config.replace_default_dump).to be false
    end

    it 'enables include_extensions by default' do
      expect(config.include_extensions).to be true
    end

    it 'enables include_functions by default' do
      expect(config.include_functions).to be true
    end

    it 'enables include_triggers by default' do
      expect(config.include_triggers).to be true
    end

    it 'enables include_views by default' do
      expect(config.include_views).to be true
    end

    it 'enables include_materialized_views by default' do
      expect(config.include_materialized_views).to be true
    end

    it 'includes rules, policies and events by default' do
      expect([config.include_rules, config.include_policies, config.include_events]).to all(be true)
    end

    it 'enables include_comments by default' do
      expect(config.include_comments).to be true
    end

    it 'enables include_domains by default' do
      expect(config.include_domains).to be true
    end

    it "sets schemas to ['public'] by default" do
      expect(config.schemas).to eq(['public'])
    end

    it 'disables schema versioning by default' do
      expect(config.enable_schema_versions).to be false
    end

    it 'sets schema_versions_limit to 10' do
      expect(config.schema_versions_limit).to eq(10)
    end

    it 'sets indent_size to 2' do
      expect(config.indent_size).to eq(2)
    end

    it 'enables section spacing by default' do
      expect(config.add_section_spacing).to be true
    end

    it 'accepts sort_tables, which has no effect, because initializers of 0.1 to 0.3 set it' do
      expect(config.sort_tables).to be true

      config.sort_tables = false
      expect { config.validate! }.not_to raise_error
    end

    it 'sets max_lines_per_file to 500' do
      expect(config.max_lines_per_file).to eq(500)
    end

    it 'sets overflow_threshold to 1.1' do
      expect(config.overflow_threshold).to eq(1.1)
    end

    it 'enables manifest generation by default' do
      expect(config.generate_manifest).to be true
    end

    # The installer sets :per_object. Another default here would rename the files of existing applications
    it 'chunks files and detects the adapter by default' do
      expect([config.file_layout, config.adapter]).to eq(%i[chunked auto])
    end
  end

  describe 'option writers' do
    it 'accepts a Pathname as output_path' do
      config.output_path = Pathname.new('/app/db/schema')

      expect(config.output_path).to eq('/app/db/schema')
    end

    it 'accepts strings for adapter and file_layout, as environment variables give them' do
      config.adapter = 'mysql'
      config.file_layout = 'per_object'

      expect([config.adapter, config.file_layout]).to eq(%i[mysql per_object])
      expect { config.validate! }.not_to raise_error
    end
  end

  describe '#validate!' do
    it 'accepts the defaults' do
      expect { config.validate! }.not_to raise_error
    end

    {
      output_path: ['', ' ', nil],
      search_path: [' ', nil, ['public']],
      schemas: [[], nil, ['audit'], %w[public audit]],
      adapter: [:oracle, 'mysql2', nil],
      file_layout: [:one_file, nil],
      indent_size: [0, -2, '2', nil],
      max_lines_per_file: [0, -100, '500', 1.5],
      overflow_threshold: [0.9, '1.1', nil, Float::INFINITY, Float::NAN, Complex(2, 1)],
      schema_versions_limit: [-1, '10', nil],
      include_views: ['true', '0', 1, nil]
    }.each do |option, values|
      values.each do |value|
        it "rejects #{option} = #{value.inspect}" do
          config.public_send(:"#{option}=", value)

          expect { config.validate! }.to raise_error(BetterStructureSql::ConfigurationError, /\Aconfig\.#{option} /)
        end
      end
    end

    {
      search_path: ['public', '"$user", public'],
      schemas: [['public'], [:public], 'public'],
      adapter: %i[auto postgresql mysql sqlite],
      file_layout: %i[chunked per_object],
      overflow_threshold: [1, 1.0, 1.5r],
      schema_versions_limit: [0, 100]
    }.each do |option, values|
      values.each do |value|
        it "accepts #{option} = #{value.inspect}" do
          config.public_send(:"#{option}=", value)

          expect { config.validate! }.not_to raise_error
        end
      end
    end

    # 'false' is truthy: the option would do the opposite of what it says
    described_class::TOGGLES.each do |toggle|
      it "rejects the string 'false' for #{toggle}" do
        config.public_send(:"#{toggle}=", 'false')

        expect { config.validate! }.to raise_error(
          BetterStructureSql::ConfigurationError, %(config.#{toggle} must be true or false, got "false")
        )
      end
    end

    it 'names the option, the valid values and the value it got' do
      config.adapter = 'postgres'

      expect { config.validate! }.to raise_error(
        BetterStructureSql::ConfigurationError,
        'config.adapter must be one of :auto, :postgresql, :mysql, :sqlite, got :postgres'
      )
    end

    it 'says that other schemas are not dumped' do
      config.schemas = %w[public audit]

      expect { config.validate! }.to raise_error(
        BetterStructureSql::ConfigurationError,
        'config.schemas must be ["public"], the only PostgreSQL schema a dump contains, got ["public", "audit"]'
      )
    end
  end
end
