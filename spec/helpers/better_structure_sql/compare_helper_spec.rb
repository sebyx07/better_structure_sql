# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::CompareHelper, type: :helper do
  def changes(old_sql, new_sql)
    BetterStructureSql::SchemaDiff.new(old_sql, new_sql, dialect: :postgresql).changes
  end

  def function(body)
    "CREATE FUNCTION f() RETURNS integer LANGUAGE sql AS $$\n#{body}\n$$;"
  end

  let(:mixed) do
    changes(
      "CREATE TABLE a (\n  id bigint,\n  email text\n);\nCREATE TABLE b (id bigint);\nCREATE VIEW v AS SELECT 1;\n" \
      'ALTER TABLE a ENABLE ROW LEVEL SECURITY;',
      "CREATE TABLE a (\n  id bigint\n);\nCREATE TABLE c (id bigint);\nCREATE VIEW v AS SELECT 2;"
    )
  end

  describe '#change_items' do
    it 'gives every change an id of its own and its risks' do
      items = helper.change_items(mixed)
      expect(items.map(&:change)).to eq(mixed)
      expect(items.map(&:id)).to eq((1..mixed.size).map { |number| "change-#{number}" })
      expect(items.map(&:risks)).to eq(mixed.map(&:risks))
    end
  end

  describe '#change_counts' do
    it 'counts risks before actions, each as text' do
      expect(helper.change_counts(helper.change_items(mixed))).to eq(
        '<ul class="counts"><li class="destructive">2 destructive</li><li class="security">1 security</li>' \
        '<li class="added">1 added</li><li class="changed">2 changed</li><li class="removed">2 removed</li></ul>'
      )
    end
  end

  describe '#change_tags' do
    it 'names the action and every risk' do
      table = helper.change_items(mixed).find { |item| item.change.name == 'b' }
      expect(helper.change_tags(table))
        .to eq('<span class="tag removed">removed</span> <span class="tag destructive">destructive</span>')
    end
  end

  describe '#risk_list' do
    def items(columns)
      table = ->(kept) { "CREATE TABLE a (\n#{[*kept, 'id bigint'].map { |column| "  #{column}" }.join(",\n")}\n);" }
      helper.change_items(changes(table.call((1..columns).map { |number| "c#{number} text" }), table.call([])))
    end

    it 'names label, object and reason, linked to the change' do
      expect(helper.risk_list(items(1))).to eq(
        '<ul class="risks"><li><span class="tag destructive">destructive</span> ' \
        'table <a href="#change-1"><code>a</code></a>: drops column c1</li></ul>'
      )
    end

    it 'lists a bounded number of risks per object and says how many there are' do
      html = helper.risk_list(items(90))
      expect(html.scan('<li>').size).to eq(described_class::MAX_RISKS_PER_CHANGE + 1)
      expect(html).to include('<li>table <a href="#change-1"><code>a</code></a>: 80 more</li>')
    end

    it 'cuts long reasons and names' do
      long = 'x' * 100_000
      html = helper.risk_list(helper.change_items(changes("CREATE TABLE #{long} (\n  #{long} text,\n  id bigint\n);", "CREATE TABLE #{long} (\n  id bigint\n);")))
      expect(html.length).to be < 2_000
    end

    it 'escapes the schema' do
      hostile = '"<script>alert(1)</script>"'
      html = helper.risk_list(helper.change_items(changes("CREATE TABLE #{hostile} (\n  #{hostile} text,\n  id bigint\n);", "CREATE TABLE #{hostile} (\n  id bigint\n);")))
      expect(html).not_to include('<script>')
      expect(html.scan('&lt;script&gt;').size).to eq(2)
    end
  end

  describe '#change_name' do
    it 'cuts names no page has room for, and escapes them' do
      expect(helper.change_name(changes('', 'CREATE VIEW v AS SELECT 1;').first)).to eq('<code>v</code>')
      expect(helper.change_name(changes('', "CREATE VIEW #{'x' * 100_000} AS SELECT 1;").first).length).to be < 600
      expect(helper.change_name(changes('', 'CREATE VIEW "<b>" AS SELECT 1;').first)).to eq('<code>&quot;&lt;b&gt;&quot;</code>')
    end
  end

  describe '#change_has_history?' do
    it 'is false for what other versions do not know by this name' do
      known, migration, unknown = [
        'CREATE VIEW v AS SELECT 1;', %(INSERT INTO "schema_migrations" (version) VALUES ('1');), 'VACUUM;'
      ].map { |sql| helper.change_has_history?(changes('', sql).first) }
      expect([known, migration, unknown]).to eq([true, false, false])
    end

    it 'is false for a name too long for a URL' do
      expect(helper.change_has_history?(changes('', "CREATE VIEW #{'x' * 10_000} AS SELECT 1;").first)).to be(false)
    end

    it 'is false for the firing order of MySQL triggers, which is no object' do
      triggers = %w[a b].map { |name| "CREATE TRIGGER #{name} BEFORE INSERT ON users FOR EACH ROW SET NEW.id = 1;" }
      order = BetterStructureSql::SchemaDiff.new(triggers.join("\n"), triggers.reverse.join("\n"), dialect: :mysql).changes.sole
      expect(order.object_type).to eq('trigger order')
      expect(helper.change_has_history?(order)).to be(false)
      expect(helper.line_diff(order, helper.diff_room)).to include('<span class="line removed">-', '<span class="line added">+')
    end
  end

  describe '#line_diff' do
    let(:room) { helper.diff_room }

    it 'renders hunks with a sign in front of every line' do
      change = changes(function('SELECT 1'), function('SELECT 2')).first
      expect(helper.line_diff(change, room)).to eq(
        "<pre class=\"diff\" tabindex=\"0\"><span class=\"hunk\">@@ -1,3 +1,3 @@</span>\n" \
        "<span class=\"line context\"> CREATE FUNCTION f() RETURNS integer LANGUAGE sql AS $$</span>\n" \
        "<span class=\"line removed\">-SELECT 1</span>\n" \
        "<span class=\"line added\">+SELECT 2</span>\n" \
        '<span class="line context"> $$;</span></pre>'
      )
    end

    it 'leaves the hunk header out of an added object' do
      expect(helper.line_diff(changes('', 'CREATE VIEW v AS SELECT 1;').first, room))
        .to eq('<pre class="diff" tabindex="0"><span class="line added">+CREATE VIEW v AS SELECT 1;</span></pre>')
    end

    it 'escapes the schema' do
      html = helper.line_diff(changes('', "COMMENT ON TABLE t IS '</pre><script>alert(1)</script>';").first, room)
      expect(html).not_to include('<script>')
      expect(html).to include('&lt;/pre&gt;&lt;script&gt;')
    end

    it 'leaves out an object with too many lines, and still shows the smaller ones after it' do
      long = changes(function("SELECT 1\n" * 6000), function("SELECT 2\n" * 6000)).first
      allow(BetterStructureSql::SchemaDiff::LineDiff).to receive(:new).and_call_original
      expect(helper.line_diff(long, room) == '<p class="notice">Line diff left out: too long for this page.</p>').to be(true)
      expect(BetterStructureSql::SchemaDiff::LineDiff).not_to have_received(:new)
      expect(helper.line_diff(mixed.first, room)).to start_with('<pre class="diff"')
    end

    it 'leaves out an object with too many bytes on few lines' do
      wide = changes('', "COMMENT ON TABLE t IS '#{'x' * described_class::MAX_DIFF_SIZE}';").first
      expect(helper.line_diff(wide, room)).to include('Line diff left out')
    end

    it 'stops once the objects of a page add up to the limit' do
      objects = Array.new(3) { changes('', function("SELECT 1\n" * 4000)).first }
      expect(objects.map { |change| helper.line_diff(change, room)[0, 4] }).to eq(['<pre', '<pre', '<p c'])
    end
  end
end
