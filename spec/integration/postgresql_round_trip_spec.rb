# frozen_string_literal: true

require 'rails_helper'

# Ground truth for the PostgreSQL dump: build a rich schema, dump it, load the
# dump into an empty database and dump again. The load must succeed, both dumps
# must be byte-identical and both databases must have the same catalog contents.
class RoundTripSourceRecord < ActiveRecord::Base
  self.abstract_class = true
end

RSpec.describe 'PostgreSQL dump round-trip' do
  # Catalog facts the dump must preserve, one sorted text line per object
  let(:catalog_fingerprint_sql) do
    <<~SQL
      SELECT 'column ' || c.relname || '.' || a.attname || ' ' || format_type(a.atttypid, a.atttypmod)
             || ' notnull=' || a.attnotnull || ' identity=' || a.attidentity::text || ' generated=' || a.attgenerated::text
             || ' collation=' || a.attcollation::regcollation::text
             || ' default=' || coalesce(pg_get_expr(ad.adbin, ad.adrelid), '')
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef ad ON ad.adrelid = a.attrelid AND ad.adnum = a.attnum
      WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'c') AND a.attnum > 0 AND NOT a.attisdropped
      UNION ALL
      SELECT 'index ' || indexdef FROM pg_indexes WHERE schemaname = 'public'
      UNION ALL
      SELECT 'partition ' || c.relname || ' ' || coalesce(pg_get_expr(c.relpartbound, c.oid), '')
             || ' key=' || coalesce(pg_get_partkeydef(c.oid), '')
      FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
      UNION ALL
      SELECT 'relation ' || c.relname || ' persistence=' || c.relpersistence::text
             || ' options=' || coalesce(array_to_string(c.reloptions, ','), '')
             || ' inherits=' || coalesce((SELECT string_agg(i.inhparent::regclass::text, ',' ORDER BY i.inhseqno)
                                          FROM pg_inherits i WHERE i.inhrelid = c.oid), '')
             || ' local_columns=' || coalesce((SELECT string_agg(a.attname || ':' || a.attislocal || ':' || a.attinhcount, ','
                                                                 ORDER BY a.attnum)
                                               FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0), '')
      FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
      UNION ALL
      SELECT 'sequence ' || sequencename || ' ' || data_type::text || ' ' || start_value || ' ' || increment_by || ' '
             || min_value || ' ' || max_value || ' ' || cache_size || ' ' || cycle
             || ' owned_by=' || coalesce((SELECT refobjid::regclass::text || '.' || refobjsubid || ':' || deptype::text
                                          FROM pg_depend WHERE objid = (schemaname || '.' || quote_ident(sequencename))::regclass
                                            AND refclassid = 'pg_class'::regclass AND deptype <> 'n'), '')
      FROM pg_sequences WHERE schemaname = 'public'
      UNION ALL
      SELECT 'trigger ' || pg_get_triggerdef(oid) || ' enabled=' || tgenabled::text FROM pg_trigger WHERE NOT tgisinternal
      UNION ALL
      SELECT 'routine ' || pg_get_functiondef(p.oid) FROM pg_proc p
      WHERE p.pronamespace = 'public'::regnamespace AND p.prokind IN ('f', 'p')
      UNION ALL
      SELECT 'view ' || c.relname || ' ' || pg_get_viewdef(c.oid) FROM pg_class c
      WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('v', 'm')
      UNION ALL
      SELECT 'enum ' || enumtypid::regtype::text || ' ' || string_agg(enumlabel, ',' ORDER BY enumsortorder)
      FROM pg_enum GROUP BY enumtypid
      UNION ALL
      SELECT 'range ' || rngtypid::regtype::text || ' ' || rngsubtype::regtype::text FROM pg_range
      UNION ALL
      SELECT 'domain ' || t.typname || ' ' || format_type(t.typbasetype, t.typtypmod) || ' notnull=' || t.typnotnull
             || ' default=' || coalesce(t.typdefault, '')
      FROM pg_type t WHERE t.typnamespace = 'public'::regnamespace AND t.typtype = 'd'
      UNION ALL
      SELECT 'comment ' || pg_describe_object(classoid, objoid, objsubid) || ' ' || description FROM pg_description d
      WHERE d.classoid IN ('pg_class'::regclass, 'pg_proc'::regclass)
        AND (d.classoid <> 'pg_class'::regclass OR d.objoid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace))
        AND (d.classoid <> 'pg_proc'::regclass OR d.objoid IN (SELECT oid FROM pg_proc WHERE pronamespace = 'public'::regnamespace))
      UNION ALL
      SELECT 'extension ' || extname FROM pg_extension
      ORDER BY 1
    SQL
  end

  let(:temp_dir) { Dir.mktmpdir }
  let(:config) do
    BetterStructureSql::Configuration.new.tap do |c|
      c.output_path = File.join(temp_dir, 'structure.sql')
    end
  end
  let(:array_cast_definitions) do
    checks = {
      'format_type_check' => ['format_type', ["'sql'", "'rb'"]],
      'output_mode_check' => ['output_mode', ["'single_file'", "'multi_file'"]],
      'varchar_literal_check' => ['varchar_literal', ["'it''s, (quoted)::character varying'", "'a::text[]'", "'path\\name'"]]
    }
    checks['format_type_unenforced_check'] = ['format_type', ["'other'", "'else'"], ' NOT ENFORCED'] if @supports_not_enforced
    checks.to_h do |name, (column, literals, suffix)|
      varchar = literals.map { |literal| "#{literal}::character varying" }
      first = "CHECK (((#{column})::text = ANY ((ARRAY[#{varchar.join(', ')}])::text[])))#{suffix}"
      stable = "CHECK (((#{column})::text = ANY (ARRAY[#{varchar.map { |element| "(#{element})::text" }.join(', ')}])))#{suffix}"
      [name, [first, stable]]
    end
  end

  before(:all) do
    skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

    base_config = ActiveRecord::Base.connection_db_config.configuration_hash
    @database_names = %w[source target].map { |role| "#{base_config[:database]}_round_trip_#{role}" }
    @database_names.each do |database|
      ActiveRecord::Base.connection.drop_database(database)
      ActiveRecord::Base.connection.create_database(database)
    end
    RoundTripSourceRecord.establish_connection(base_config.merge(database: @database_names.first))
    with_target { ActiveRecord::Base.establish_connection(base_config.merge(database: @database_names.last)) }
    source = RoundTripSourceRecord.connection
    source.execute(File.read(File.expand_path('../fixtures/postgresql_round_trip.sql', __dir__)))
    @supports_not_enforced = source.select_value('SHOW server_version_num').to_i >= 180_000
    if @supports_not_enforced
      source.execute(<<~SQL)
        ALTER TABLE array_cast_checks ADD CONSTRAINT format_type_unenforced_check
          CHECK (format_type IN ('other', 'else')) NOT ENFORCED
      SQL
    end
  end

  after(:all) do
    next unless @database_names

    RoundTripSourceRecord.remove_connection
    with_target { ActiveRecord::Base.remove_connection }
    @database_names.each { |database| ActiveRecord::Base.connection.drop_database(database) }
  end

  before do
    with_target { ActiveRecord::Base.connection.execute('DROP SCHEMA public CASCADE; CREATE SCHEMA public;') }
  end

  after { FileUtils.rm_rf(temp_dir) }

  def dump(connection)
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
  end

  def with_target(&)
    ActiveRecord::Base.connected_to(role: :round_trip_target, &)
  end

  def directory_bytes(path)
    Dir.glob('**/*', File::FNM_DOTMATCH, base: path).select do |relative|
      File.file?(File.join(path, relative))
    end.index_with { |relative| File.binread(File.join(path, relative)) }
  end

  def constraint_fingerprint(connection)
    connection.select_all(<<~SQL).map do |row|
      SELECT conrelid::regclass::text AS relation_name, contypid::regtype::text AS domain_name,
             conname, contype, convalidated, connoinherit, conislocal, coninhcount,
             CASE WHEN conrelid = 'array_cast_checks'::regclass THEN conkey::text END AS check_columns,
             pg_get_constraintdef(oid) AS definition
      FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND contype <> 'n'
      ORDER BY relation_name, domain_name, conname
    SQL
      first, stable = array_cast_definitions[row['conname']]
      # Accept only the known alternate spellings for these fixture constraints.
      if row['relation_name'] == 'array_cast_checks' && row['contype'] == 'c' && row['definition'] == first
        row.merge('definition' => stable)
      else
        row
      end
    end
  end

  def expect_emitted_array_checks(sql)
    names = array_cast_definitions.keys.join('|')
    actual = sql.lines.grep(/\A(?:  |ALTER TABLE "array_cast_checks" ADD )CONSTRAINT "(?:#{names})" /)
                .map { |line| line.strip.delete_suffix(',') }
    expected = array_cast_definitions.map do |name, (_, stable)|
      clause = %(CONSTRAINT "#{name}" #{stable})
      name == 'format_type_unenforced_check' ? %(ALTER TABLE "array_cast_checks" ADD #{clause};) : clause
    end
    expect(actual).to eq(expected)
  end

  def insert_check_row(connection, values)
    quoted = values.map { |value| connection.quote(value) }.join(', ')
    connection.execute("INSERT INTO array_cast_checks VALUES (#{quoted})")
  end

  def expect_array_cast_checks(connection)
    valid_row = ['sql', 'multi_file', "it's, (quoted)", "it's, (quoted)::character varying"]
    connection.transaction do
      insert_check_row(connection, valid_row)
      insert_check_row(connection, ['rb', 'single_file', 'a::text[]', 'a::text[]'])
      insert_check_row(connection, ['sql', 'single_file', 'a::text[]', 'path\name'])
      raise ActiveRecord::Rollback
    end

    %w[format_type_check output_mode_check literal_value_check varchar_literal_check].each_with_index do |name, index|
      invalid_row = valid_row.dup
      invalid_row[index] = 'invalid'
      expect { insert_check_row(connection, invalid_row) }.to raise_error(ActiveRecord::StatementInvalid) do |error|
        expect(error.cause).to be_a(PG::CheckViolation)
        expect(error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)).to eq(name)
      end
    end
  end

  def expect_unenforced_check(connection)
    enforced = connection.select_value(<<~SQL)
      SELECT conenforced FROM pg_constraint
      WHERE conrelid = 'array_cast_checks'::regclass AND conname = 'format_type_unenforced_check'
    SQL
    expect(enforced).to be(false)
  end

  def expect_matching_catalogs(source, target)
    expect(target.select_values(catalog_fingerprint_sql)).to eq(source.select_values(catalog_fingerprint_sql))
    expect(constraint_fingerprint(target)).to eq(constraint_fingerprint(source))
    expect_array_cast_checks(source)
    expect_array_cast_checks(target)
    expect_unenforced_check(target) if @supports_not_enforced
  end

  it 'reloads the dump into an empty database and dumps it again identically' do
    source = RoundTripSourceRecord.connection
    dump(source)
    first_dump = File.binread(config.output_path)

    with_target do
      BetterStructureSql::SchemaLoader.new(config).load
      config.output_path = File.join(temp_dir, 'reloaded.sql')
      target = ActiveRecord::Base.connection
      dump(target)

      expect(File.binread(config.output_path)).to eq(first_dump)
      expect_emitted_array_checks(first_dump)
      expect_matching_catalogs(source, target)
    end
  end

  it 'reloads a multi-file dump in directory order and dumps it again identically' do
    source = RoundTripSourceRecord.connection
    config.output_path = File.join(temp_dir, 'schema')
    config.max_lines_per_file = 20

    dump(source)
    first_dump = directory_bytes(config.output_path)
    expect(first_dump).to have_key('_manifest.json')

    with_target do
      BetterStructureSql::SchemaLoader.new(config).load
      config.output_path = File.join(temp_dir, 'reloaded')
      target = ActiveRecord::Base.connection
      dump(target)

      expect(directory_bytes(config.output_path)).to eq(first_dump)
      expect_emitted_array_checks(first_dump.values_at(*first_dump.keys.grep(%r{\A05_tables/})).join("\n"))
      expect_matching_catalogs(source, target)
    end
  end

  it 'restores the catalog table mode when a temporary table shadows its name' do
    source = RoundTripSourceRecord.connection
    source.transaction do
      source.execute('CREATE TEMPORARY TABLE "Users" (id bigint)')
      adapter = BetterStructureSql::Adapters::Registry.adapter_for(source)
      trigger = adapter.fetch_triggers(source).find { |entry| entry[:name] == 'users_touch' }
      source.execute('DROP TRIGGER users_touch ON public."Users"')
      source.execute(BetterStructureSql::Generators::TriggerGenerator.new(config).generate(trigger))

      mode = source.select_value(<<~SQL)
        SELECT tgenabled FROM pg_trigger
        WHERE tgrelid = 'public."Users"'::regclass AND tgname = 'users_touch'
      SQL
      expect(mode).to eq('A')
      expect(source.select_value("SELECT count(*) FROM pg_trigger WHERE tgrelid = 'pg_temp.\"Users\"'::regclass")).to eq(0)
      raise ActiveRecord::Rollback
    end
  end

  it 'creates functions, views and materialized views after everything they depend on' do
    statements = dump(RoundTripSourceRecord.connection)
    position = ->(fragment) { statements.index(fragment) || raise("#{fragment} not dumped") }

    expect(statements).to include('SET check_function_bodies = false;')
    expect(position['FUNCTION public.b_double']).to be < position['FUNCTION public.a_quadruple']
    expect(position['FUNCTION public.a_quadruple']).to be < position['CREATE TABLE']
    expect(statements.rindex('CREATE TABLE')).to be < position['FUNCTION public.pending_orders']
    expect(position['FUNCTION public.pending_orders']).to be < position['VIEW "a_pending_order_labels"']
    expect(position['MATERIALIZED VIEW IF NOT EXISTS "order_totals"']).to be < position['VIEW "big_spenders"']
    expect(position['VIEW "big_spenders"']).to be < position['MATERIALIZED VIEW IF NOT EXISTS "a_big_spender_count"']
    expect(position['VIEW "big_spenders"']).to be < position['FUNCTION public.a_list_big_spenders']
    expect(position['FUNCTION public.a_list_big_spenders']).to be < position['VIEW "a_spender_ids"']
  end

  it 'creates custom types after the types and functions they use, and inheritance parents before children' do
    statements = dump(RoundTripSourceRecord.connection)
    position = ->(fragment) { statements.index(fragment) || raise("#{fragment} not dumped") }

    expect(position['TYPE "z_kind"']).to be < position['TYPE "a_pair"']
    expect(position['DOMAIN "b_contact_email"']).to be < position['TYPE "a_contact"']
    expect(position['FUNCTION public.z_is_even']).to be < position['DOMAIN "a_even_int"']
    expect(position['DOMAIN "a_even_int"']).to be < position['FUNCTION public.a_double_even']
    expect(statements.rindex('CREATE TABLE')).to be < position['FUNCTION public.a_next_ticket']
    expect(position['TABLE IF NOT EXISTS "z_vehicles"']).to be < position['TABLE IF NOT EXISTS "b_cars"']
    expect(position['TABLE IF NOT EXISTS "b_cars"']).to be < position['TABLE IF NOT EXISTS "a_sports_cars"']
  end
end
