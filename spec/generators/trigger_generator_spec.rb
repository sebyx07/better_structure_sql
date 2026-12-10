# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::Generators::TriggerGenerator do
  subject(:generator) { described_class.new }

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

    it 'adds semicolon if missing' do
      trigger = {
        name: 'simple_trigger',
        schema: 'public',
        table_name: 'posts',
        definition: 'CREATE TRIGGER simple_trigger AFTER INSERT ON posts FOR EACH ROW EXECUTE FUNCTION log_insert()'
      }
      result = generator.generate(trigger)

      expect(result).to end_with(';')
    end

    it 'does not add duplicate semicolon' do
      trigger = {
        name: 'simple_trigger',
        schema: 'public',
        table_name: 'posts',
        definition: 'CREATE TRIGGER simple_trigger AFTER INSERT ON posts FOR EACH ROW EXECUTE FUNCTION log_insert();'
      }
      result = generator.generate(trigger)

      expect(result).to end_with(';')
      expect(result).not_to end_with(';;')
    end
  end
end
