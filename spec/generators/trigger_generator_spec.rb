# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::TriggerGenerator do
  include_context 'with a generator'

  describe '#generate' do
    it 'generates trigger definition from pg_get_triggerdef' do
      trigger = {
        name: 'update_timestamp_trigger',
        schema: 'public',
        table_name: 'users',
        definition: 'CREATE TRIGGER update_timestamp_trigger BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION update_timestamp()'
      }
      result = generator.generate(trigger)

      expect(result).to eq('CREATE TRIGGER update_timestamp_trigger BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION update_timestamp();')
    end

    { 'A' => 'ENABLE ALWAYS', 'R' => 'ENABLE REPLICA', 'D' => 'DISABLE' }.each do |mode, action|
      it "preserves PostgreSQL #{mode} firing mode after creating the trigger" do
        trigger = {
          name: 'audit"trigger', schema: 'odd"schema', table_name: 'odd"table', enabled: mode,
          definition: 'CREATE TRIGGER audit AFTER INSERT ON users FOR EACH STATEMENT EXECUTE FUNCTION audit()'
        }

        expect(generator.generate(trigger)).to eq(<<~SQL.strip)
          CREATE TRIGGER audit AFTER INSERT ON users FOR EACH STATEMENT EXECUTE FUNCTION audit();
          ALTER TABLE ONLY "odd""schema"."odd""table" #{action} TRIGGER "audit""trigger";
        SQL
      end
    end

    it 'leaves the default origin firing mode byte-identical to its definition' do
      definition = 'CREATE TRIGGER audit AFTER INSERT ON users FOR EACH STATEMENT EXECUTE FUNCTION audit();'
      trigger = { name: 'audit', schema: 'public', table_name: 'users', definition:, enabled: 'O' }

      expect(generator.generate(trigger)).to eq(definition)
    end

    it 'qualifies public tables even when a temporary table shadows their name' do
      trigger = {
        name: 'audit', schema: 'public', table_name: 'users', enabled: 'A',
        definition: 'CREATE TRIGGER audit AFTER INSERT ON users FOR EACH STATEMENT EXECUTE FUNCTION audit();'
      }

      expect(generator.generate(trigger)).to eq(<<~SQL.strip)
        CREATE TRIGGER audit AFTER INSERT ON users FOR EACH STATEMENT EXECUTE FUNCTION audit();
        ALTER TABLE ONLY "public"."users" ENABLE ALWAYS TRIGGER "audit";
      SQL
    end

    it 'restores an inherited partition trigger mode without creating the clone again' do
      trigger = {
        name: 'audit', schema: 'public', table_name: 'events_2024', enabled: 'R', inherited: true,
        definition: 'CREATE TRIGGER audit AFTER INSERT ON events_2024 FOR EACH ROW EXECUTE FUNCTION audit()'
      }

      expect(generator.generate(trigger)).to eq('ALTER TABLE ONLY "public"."events_2024" ENABLE REPLICA TRIGGER "audit";')
    end

    it 'leaves a complete MySQL definition alone, a body ending in a comment included' do
      definition = 'CREATE TRIGGER `note` BEFORE INSERT ON `docs` FOR EACH ROW ' \
                   "SET NEW.hint = 'CREATE DEFINER=`root`@`%` TRIGGER' -- sample\n;"
      trigger = { name: 'note', table_name: 'docs', event: 'INSERT', timing: 'BEFORE', definition: }

      expect(generator.generate(trigger)).to eq(definition)
    end

    it 'terminates a SQLite definition from sqlite_master after its END' do
      definition = "CREATE TRIGGER note AFTER INSERT ON docs\nBEGIN\n  UPDATE docs SET hint = 1;\nEND"
      trigger = { schema: 'main', name: 'note', table_name: 'docs', timing: 'AFTER', event: 'INSERT', definition: }

      expect(generator.generate(trigger)).to eq("#{definition};")
    end
  end
end
