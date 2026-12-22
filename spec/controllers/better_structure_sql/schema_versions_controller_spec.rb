# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::SchemaVersionsController, type: :controller do
  render_views

  # Use the engine's routes
  routes { BetterStructureSql::Engine.routes }

  # Helper to create test schema version using factory
  def create_schema_version(content_size: 1000)
    content = 'A' * content_size
    create(:schema_version, content:)
  end

  def select_statements
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      statements << payload[:sql] if payload[:sql].start_with?('SELECT') && payload[:name] != 'SCHEMA'
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  # Lets another process act at one moment of a request: after the first query for stored versions
  def after_first_query
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
      next unless event.payload[:sql].match?(/\ASELECT.*schema_versions/)

      ActiveSupport::Notifications.unsubscribe(subscriber)
      yield
    end
  end

  # The chunks a streamed body yields. response.body joins them into one
  # String on Rails < 8.0, so read the response stream instead.
  def streamed_chunks
    response.stream.enum_for(:each).to_a
  end

  # Lets update_all store a format the real table refuses
  def allow_any_format_type
    ActiveRecord::Base.connection.remove_check_constraint(
      :better_structure_sql_schema_versions, name: 'format_type_check', if_exists: true
    )
  end

  def stub_environment(name)
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new(name))
  end

  after { BetterStructureSql::Engine.reset_authentication! }

  describe 'access control' do
    context 'when nothing is configured' do
      it 'allows access in development' do
        stub_environment('development')
        get :index
        expect(response).to have_http_status(:success)
      end

      %w[production staging].each do |environment|
        it "denies access in #{environment} with setup instructions" do
          stub_environment(environment)
          get :index
          expect(response).to have_http_status(:forbidden)
          expect(response.body).to include('BetterStructureSql::Engine.authenticate_with')
          expect(response.body).to include('BetterStructureSql::Engine.authentication_handled_by_routes!')
        end
      end

      it 'denies downloads in production without leaking content' do
        version = create(:schema_version, content: 'CREATE TABLE secrets (id bigint);')
        stub_environment('production')

        %i[show raw download].each do |action|
          get action, params: { id: version.id }
          expect(response).to have_http_status(:forbidden)
          expect(response.body).not_to include('secrets')
        end
      end

      it 'denies compare and history in production without reading a version' do
        versions = Array.new(2) { |i| create(:schema_version, content: "CREATE TABLE secrets#{i} (id bigint);") }
        stub_environment('production')

        statements = select_statements do
          get :compare, params: { from: versions.first.id, to: versions.last.id }
          expect(response).to have_http_status(:forbidden)
          expect(response.body).not_to include('secrets')

          get :history, params: { name: 'secrets1' }
          expect(response).to have_http_status(:forbidden)
          expect(response.body).not_to include('secrets')
        end
        expect(statements).to be_empty
      end
    end

    context 'when the routes handle authentication' do
      it 'allows access in production' do
        BetterStructureSql::Engine.authentication_handled_by_routes!
        stub_environment('production')
        get :index
        expect(response).to have_http_status(:success)
      end
    end

    context 'with an authenticator' do
      before { stub_environment('production') }

      it 'allows access when the block returns true' do
        BetterStructureSql::Engine.authenticate_with { |controller| controller.params[:token] == 'secret' }
        2.times { create(:schema_version) }
        [[:index, {}], [:compare, {}], [:history, { name: 'test' }]].each do |action, params|
          get action, params: params.merge(token: 'secret')
          expect(response).to have_http_status(:success)
          get(action, params:)
          expect(response).to have_http_status(:forbidden)
        end
      end

      it 'responds 403 when the block returns false' do
        BetterStructureSql::Engine.authenticate_with { |_controller| false }
        get :index
        expect(response).to have_http_status(:forbidden)
        expect(response.body).to eq('Forbidden')
      end

      it 'is enforced in development too' do
        stub_environment('development')
        BetterStructureSql::Engine.authenticate_with { |_controller| false }
        get :index
        expect(response).to have_http_status(:forbidden)
      end

      it 'keeps the response rendered by the block' do
        BetterStructureSql::Engine.authenticate_with { |controller| controller.head(:unauthorized) && false }
        get :index
        expect(response).to have_http_status(:unauthorized)
      end

      it 'requires a block' do
        expect { BetterStructureSql::Engine.authenticate_with }.to raise_error(ArgumentError, /requires a block/)
      end
    end

    it 'protects against request forgery' do
      expect(described_class.forgery_protection_strategy).to eq(ActionController::RequestForgeryProtection::ProtectionMethods::Exception)
    end

    it 'forbids caching of responses' do
      %i[index compare].each do |action|
        get action
        expect(response.headers['Cache-Control']).to eq('no-store')
      end
    end
  end

  describe 'GET #index' do
    context 'with no schema versions' do
      it 'returns success' do
        get :index
        expect(response).to have_http_status(:success)
      end

      it 'assigns empty array' do
        get :index
        expect(assigns(:schema_versions)).to eq([])
      end

      it 'renders the empty state' do
        get :index
        expect(response.body).to include('No Schema Versions Yet')
      end

      it 'names the task that stores a version' do
        get :index
        expect(response.body).to include('<code>rails db:schema:store</code>')
        expect(response.body).not_to include('db:schema:dump')
      end
    end

    context 'with schema versions' do
      before do
        @version1 = create(:schema_version)
        sleep 0.01 # Ensure different created_at timestamps
        @version2 = create(:schema_version)
      end

      it 'returns success' do
        get :index
        expect(response).to have_http_status(:success)
      end

      it 'assigns all versions ordered by created_at DESC' do
        get :index
        versions = assigns(:schema_versions).to_a # Force load into array
        expect(versions.length).to eq(2)
        expect(versions.first.id).to eq(@version2.id) # Most recent first
      end

      it 'never selects the content or zip_archive columns' do
        statements = select_statements { get :index }
        expect(statements.join("\n")).not_to match(/\.\*|"content"|`content`|zip_archive/)
      end

      it 'runs a fixed number of queries regardless of the number of versions' do
        baseline = select_statements { get :index }.size
        5.times { create(:schema_version) }
        expect(select_statements { get :index }.size).to eq(baseline)
      end

      it 'escapes stored values' do
        allow_any_format_type
        BetterStructureSql::SchemaVersion.where(id: @version2.id)
                                         .update_all(pg_version: '<script>alert(1)</script>', format_type: '"><img src=x>')
        get :index
        expect(response.body).not_to include('<script>alert(1)</script>')
        expect(response.body).not_to include('<img src=x>')
        expect(response.body).to include('&lt;script&gt;alert(1)&lt;/script&gt;')
      end
    end

    context 'with more versions than fit on a page' do
      before do
        stub_const("#{described_class}::PER_PAGE", 2)
        @versions = Array.new(5) { |i| create(:schema_version, created_at: Time.utc(2024, 1, 1) + i.days) }
      end

      it 'limits the first page to PER_PAGE versions, newest first' do
        get :index
        expect(assigns(:schema_versions).map(&:id)).to eq(@versions.last(2).reverse.map(&:id))
      end

      it 'shows the total number of versions, not the page size' do
        get :index
        expect(assigns(:total_count)).to eq(5)
        expect(response.body).to include('Total: 5')
        expect(response.body).to include('Page 1 of 3')
      end

      it 'returns the requested page' do
        get :index, params: { page: 3 }
        expect(assigns(:schema_versions).map(&:id)).to eq([@versions.first.id])
      end

      it 'links to the next page' do
        get :index
        expect(response.body).to include('/schema_versions?page=2')
      end

      it 'orders versions with identical timestamps deterministically' do
        BetterStructureSql::SchemaVersion.update_all(created_at: Time.utc(2024, 1, 1))
        ids = (1..3).flat_map do |page|
          get :index, params: { page: }
          assigns(:schema_versions).map(&:id)
        end
        expect(ids).to eq(@versions.map(&:id).reverse)
      end

      ['0', '-4', 'abc', '99999999999999999999999', '2; DROP TABLE x'].each do |page|
        it "clamps the invalid page #{page.inspect} into range" do
          get :index, params: { page: }
          expect(response).to have_http_status(:success)
          expect(assigns(:page)).to be_between(1, 3)
        end
      end
    end

    it 'defaults to 100 versions per page' do
      expect(described_class::PER_PAGE).to eq(100)
    end
  end

  describe 'GET #show' do
    context 'with small file (< 1MB)' do
      let(:version) { create_schema_version(content_size: 1000) }

      it 'returns success' do
        get :show, params: { id: version.id }
        expect(response).to have_http_status(:success)
      end

      it 'loads full content' do
        get :show, params: { id: version.id }
        schema_version = assigns(:schema_version)
        expect(schema_version.content).to be_present
        expect(schema_version.content.bytesize).to eq(1000)
      end

      it 'does not select the zip_archive column' do
        version
        statements = select_statements { get :show, params: { id: version.id } }
        expect(statements.join("\n")).not_to match(/\.\*|zip_archive/)
      end
    end

    context 'with HTML in the schema content' do
      let(:version) { create(:schema_version, content: "COMMENT ON TABLE t IS '</pre><script>alert(1)</script>';") }

      it 'escapes the content' do
        get :show, params: { id: version.id }
        expect(response.body).not_to include('<script>alert(1)</script>')
        expect(response.body).to include('&lt;/pre&gt;&lt;script&gt;alert(1)&lt;/script&gt;')
      end
    end

    context 'with large file (> 1MB)' do
      let(:version) { create_schema_version(content_size: 2_000_000) }

      it 'returns success' do
        get :show, params: { id: version.id }
        expect(response).to have_http_status(:success)
      end

      it 'does not load content' do
        get :show, params: { id: version.id }
        expect(assigns(:schema_version).content).to be_nil
      end

      it 'explains that the content is too large to display' do
        get :show, params: { id: version.id }
        expect(response.body).to include('too large to display')
        expect(response.body).not_to include('data-copy-target')
      end

      it 'includes content_size' do
        get :show, params: { id: version.id }
        schema_version = assigns(:schema_version)
        expect(schema_version.content_size).to eq(2_000_000)
      end
    end

    it 'says when the content is not what was stored' do
      version = create(:schema_version, content: 'CREATE TABLE a (id bigint);')
      get :show, params: { id: version.id }
      expect(response.body).not_to include('damaged')

      version.update_columns(content: 'CREATE TABLE a')
      get :show, params: { id: version.id }
      expect(response.body).to include("Version ##{version.id} is damaged")
    end

    context 'with a multi-file version' do
      let(:version) { create(:schema_version, :multi_file) }

      it 'renders the multi-file notice and combined content' do
        get :show, params: { id: version.id }
        expect(response.body).to include('Download ZIP Archive')
        expect(response.body).to include('5 files')
        expect(response.body).to include('CREATE TABLE test')
      end
    end

    context 'with non-existent version' do
      it 'returns 404' do
        get :show, params: { id: 99_999 }
        expect(response).to have_http_status(:not_found)
      end

      it 'renders error message' do
        get :show, params: { id: 99_999 }
        expect(response.body).to include('Schema version not found')
      end

      it 'returns 404 for an id beyond the bigint range' do
        get :show, params: { id: '99999999999999999999999' }
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe 'GET #compare' do
    let!(:oldest) { create(:schema_version, content: 'CREATE TABLE a (id bigint);', created_at: Time.utc(2024, 1, 1)) }
    let!(:middle) { create(:schema_version, content: "CREATE TABLE a (\n  id bigint,\n  email text\n);", created_at: Time.utc(2024, 1, 2)) }
    let!(:latest) do
      create(:schema_version, content: "CREATE TABLE a (\n  id bigint\n);\nCREATE VIEW v AS SELECT 1;", created_at: Time.utc(2024, 1, 3))
    end

    def compared
      [assigns(:from)&.id, assigns(:to)&.id]
    end

    def changes
      assigns(:changes).map { |change| [change.action, change.object_type, change.name] }
    end

    it 'compares the two latest versions by default' do
      get :compare
      expect(response).to have_http_status(:success)
      expect(compared).to eq([middle.id, latest.id])
      expect(changes).to eq([[:changed, 'table', 'a'], [:added, 'view', 'v']])
    end

    it 'compares the requested versions, in the requested direction' do
      get :compare, params: { from: latest.id, to: oldest.id }
      expect(compared).to eq([latest.id, oldest.id])
      expect(changes).to include([:removed, 'view', 'v'])
    end

    it 'compares a version with the one stored before it' do
      get :compare, params: { to: middle.id }
      expect(compared).to eq([oldest.id, middle.id])
    end

    it 'orders versions stored at the same time by id' do
      BetterStructureSql::SchemaVersion.update_all(created_at: Time.utc(2024, 1, 1))
      get :compare
      expect(compared).to eq([middle.id, latest.id])
    end

    it 'shows counts, labels and the line diff of every object' do
      get :compare
      expect(response.body).to include('<li class="destructive">1 destructive</li>', '<li class="added">1 added</li>')
      expect(response.body).to include('drops column email')
      expect(response.body).to include('<span class="line removed">-  email text</span>')
      expect(response.body.index('1 destructive')).to be < response.body.index('1 added')
    end

    it 'has no inline event handlers or style attributes' do
      get :compare
      expect(response.body).not_to match(/\son[a-z]+=|\sstyle=/)
    end

    it 'escapes names, lines and reasons' do
      hostile = '"<script>alert(1)</script>"'
      from = create(:schema_version, content: "CREATE TABLE #{hostile} (\n  #{hostile} bigint,\n  id bigint\n);")
      to = create(:schema_version, content: "CREATE TABLE #{hostile} (\n  id bigint\n);\nCREATE VIEW #{hostile} AS SELECT 1;")
      get :compare, params: { from: from.id, to: to.id }
      expect(response.body).not_to include('<script>alert')
      expect(response.body.scan('&lt;script&gt;alert(1)').size).to be >= 4
    end

    it 'reads the content of both versions in one query and never the ZIP archive' do
      statements = select_statements { get :compare }
      expect(statements.grep(/"content"|`content`/).size).to eq(1)
      expect(statements.join("\n")).not_to match(/\.\*|zip_archive/)
    end

    it 'says when both versions hold the same text' do
      create(:schema_version, content: latest.content)
      get :compare
      expect(response.body).to include('No changes: both versions are the same')
      expect(response.body).not_to include('damaged')
    end

    # What a cut off version and the one stored again after it look like
    it 'compares the texts and not their hashes, and names a version whose content does not match its hash' do
      BetterStructureSql::SchemaVersion.where(id: middle.id).update_all(content_hash: latest.content_hash)
      get :compare
      expect(changes).to eq([[:changed, 'table', 'a'], [:added, 'view', 'v']])
      expect(response.body.scan(/Version #(\d+) is damaged/).flatten.map(&:to_i)).to eq([middle.id])
    end

    it 'says when only the text differs' do
      create(:schema_version, content: "-- reordered\nCREATE VIEW v AS SELECT 1;\nCREATE TABLE a (\n  id bigint\n);")
      get :compare
      expect(response.body).to include('No object changed')
    end

    it 'explains itself when there is nothing to compare with' do
      get :compare, params: { to: oldest.id }
      expect(response).to have_http_status(:success)
      expect(response.body).to include('no earlier version')

      BetterStructureSql::SchemaVersion.delete_all
      get :compare
      expect(response).to have_http_status(:success)
      expect(response.body).to include('no earlier version')
    end

    it 'responds 404 when the first version ever is stored during the request for it' do
      BetterStructureSql::SchemaVersion.delete_all
      after_first_query { create(:schema_version, id: 4711) }
      get :compare, params: { from: 4711 }
      expect(response).to have_http_status(:not_found)
    end

    it 'responds 404 when every version is deleted during the request' do
      after_first_query { BetterStructureSql::SchemaVersion.delete_all }
      get :compare, params: { from: oldest.id }
      expect(response).to have_http_status(:not_found)
    end

    it 'treats blank ids as missing, as an incomplete form sends them' do
      get :compare, params: { from: '', to: '' }
      expect(compared).to eq([middle.id, latest.id])
    end

    ['abc', '1abc', '-1', "1' OR '1'='1", "1\n2", '99999999', '99999999999999999999999'].each do |id|
      it "responds 404 for the id #{id.inspect}" do
        get :compare, params: { from: id }
        expect(response).to have_http_status(:not_found)
        get :compare, params: { to: id }
        expect(response).to have_http_status(:not_found)
      end
    end

    it 'responds 404 for nested parameters' do
      get :compare, params: { from: { id: 1 }, to: [2] }
      expect(response).to have_http_status(:not_found)
    end

    it 'uses the dialect of the database the versions are stored in' do
      adapter = instance_double(BetterStructureSql::Adapters::BaseAdapter, dialect: :mysql)
      allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).and_return(adapter)
      allow(BetterStructureSql::SchemaDiff).to receive(:new).and_call_original
      get :compare
      expect(BetterStructureSql::SchemaDiff).to have_received(:new).with(middle.content, latest.content, dialect: :mysql)
    end

    context 'with Ruby schemas' do
      let(:ruby) { create(:schema_version, format_type: 'rb', content: "create_table \"a\" do |t|\n  t.text \"b\"\nend\n") }

      it 'shows a plain line diff' do
        from = create(:schema_version, format_type: 'rb', content: "create_table \"a\" do |t|\nend\n")
        get :compare, params: { from: from.id, to: ruby.id }
        expect(changes).to eq([[:changed, 'file', 'schema.rb']])
        expect(response.body).to include('<span class="line added">+  t.text &quot;b&quot;</span>')
      end

      it 'says that Ruby and SQL cannot be compared, without reading them' do
        statements = select_statements { get :compare, params: { from: latest.id, to: ruby.id } }
        expect(response.body).to include('cannot be compared')
        expect(statements.join("\n")).not_to match(/"content"|`content`/)
      end
    end

    context 'when the schemas are large' do
      it 'does not read versions above the size limit' do
        BetterStructureSql::SchemaVersion.where(id: latest.id).update_all(content_size: described_class::MAX_COMPARE_SIZE)
        statements = select_statements { get :compare }
        expect(statements.join("\n")).not_to match(/"content"|`content`/)
        expect(response).to have_http_status(:success)
        expect(response.body).to include('too large to compare', "/schema_versions/#{latest.id}/download")
      end

      it 'lists objects without a line diff once the page is full' do
        long = ->(value) { "CREATE FUNCTION f() RETURNS integer LANGUAGE sql AS $$\n#{"SELECT #{value};\n" * 6000}$$;" }
        from = create(:schema_version, content: long.call(1))
        to = create(:schema_version, content: "#{long.call(2)}\nCREATE VIEW v AS SELECT 1;")
        get :compare, params: { from: from.id, to: to.id }
        expect(response.body).to include('<code>f()</code>', 'Line diff left out', '+CREATE VIEW v AS SELECT 1;')
      end

      it 'lists a bounded number of objects per type and says how many there are' do
        stub_const('BetterStructureSql::CompareHelper::MAX_CHANGES_PER_TYPE', 3)
        to = create(:schema_version, content: (1..5).map { |i| "CREATE VIEW v#{i} AS SELECT 1;" }.join("\n"))
        from = create(:schema_version, content: (1..5).map { |i| "CREATE TABLE t#{i} (id bigint);" }.join("\n"))
        get :compare, params: { from: from.id, to: to.id }
        expect(response.body.scan('<details').size).to eq(6)
        expect(response.body).to include('Only the first 3 of 5 are listed', 'Only the first 3 of 5 objects are listed')
        expect(response.body).to include("<code>rails \"db:schema:diff[#{from.id},#{to.id}]\"</code>")
        expect(response.body).to include('5 destructive', '5 removed', '5 added')
      end

      it 'stays small when one table loses thousands of columns, on both pages' do
        from = create(:schema_version, content: "CREATE TABLE wide (\n#{(1..20_000).map { |number| "  c#{number} text,\n" }.join}  id bigint\n);")
        to = create(:schema_version, content: "CREATE TABLE wide (\n  id bigint\n);")

        get :compare, params: { from: from.id, to: to.id }
        expect(response.body).to include('drops column c1', '19,990 more')
        expect(response.body.bytesize).to be < 100.kilobytes

        get :history, params: { object_type: 'table', name: 'wide' }
        expect(response.body).to include('drops column c1', '19,990 more')
        expect(response.body.bytesize).to be < 100.kilobytes
      end

      # The worst the size limit lets through: every object of two schemas differs
      it 'bounds the work and the page in the worst case' do
        # The real limit takes 5 times as long; the work grows linearly
        stub_const("#{described_class}::MAX_COMPARE_SIZE", 2.megabytes)
        schema = lambda do |type|
          table = ->(i) { "CREATE TABLE t#{i} (\n#{Array.new(20) { |c| "  column_#{c} #{type}" }.join(",\n")}\n);\n" }
          (1..).lazy.map(&table).each_with_object(+'') do |sql, text|
            break text if text.bytesize + sql.bytesize > described_class::MAX_COMPARE_SIZE / 2

            text << sql
          end
        end
        from = create(:schema_version, content: schema.call('bigint'))
        to = create(:schema_version, content: schema.call('text  '))

        started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
        get :compare, params: { from: from.id, to: to.id }
        seconds = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started

        expect(assigns(:changes).size).to be > 1_000
        expect(response.body.bytesize).to be < 2.megabytes
        # Takes about 1s: this catches quadratic work, not a slow machine
        expect(seconds).to be < 20
      end
    end
  end

  describe 'GET #history' do
    before do
      [
        'CREATE TABLE other (id bigint);',
        'CREATE TABLE users (id bigint);',
        "CREATE TABLE users (\n  id bigint,\n  email text\n);",
        "CREATE TABLE users (\n  id bigint,\n  email text\n);\nCREATE VIEW v AS SELECT 1;",
        'CREATE VIEW v AS SELECT 1;'
      ].each_with_index { |content, day| create(:schema_version, content:, created_at: Time.utc(2024, 1, 1) + day.days) }
    end

    let(:ids) { BetterStructureSql::SchemaVersion.order(:created_at).ids }

    def entries
      assigns(:history).entries.map { |entry| [entry.version_id, entry.change.action] }
    end

    it 'lists the versions that added, changed or removed the object, newest first' do
      get :history, params: { object_type: 'table', name: 'users' }
      expect(response).to have_http_status(:success)
      expect(entries).to eq([[ids[4], :removed], [ids[2], :changed], [ids[1], :added]])
    end

    it 'links every entry to the two versions it was found between' do
      get :history, params: { object_type: 'table', name: 'users' }
      links = response.body.scan(%r{/schema_versions/compare\?from=(\d+)&amp;to=(\d+)}).map { |pair| pair.map(&:to_i) }
      expect(links).to eq([ids[3, 2], ids[1, 2], ids[0, 2]])
      expect(response.body).to include("All changes from ##{ids[1]} to ##{ids[2]}")

      get :compare, params: { from: ids[1], to: ids[2] }
      expect(assigns(:from).id).to eq(ids[1])
      expect(response.body).to include('/schema_versions/history?name=users&amp;object_type=table')
    end

    it 'labels destructive steps and shows the line diff' do
      get :history, params: { object_type: 'table', name: 'users' }
      expect(response.body).to include('<span class="tag destructive">destructive</span>', '<span class="line added">+  email text</span>')
    end

    it 'leaves out a damaged version, and says so' do
      BetterStructureSql::SchemaVersion.where(id: ids[2]).update_all(content: 'CREATE TABLE cut')
      get :history, params: { object_type: 'table', name: 'users' }
      expect(entries).to eq([[ids[4], :removed], [ids[3], :changed], [ids[1], :added]])
      expect(response.body).to include("Version ##{ids[2]} is damaged", 'It was left out here.')
    end

    it 'says when the object is older than the versions searched' do
      get :history, params: { object_type: 'table', name: 'other' }
      expect(response.body).to include('already in the oldest version')
    end

    it 'says when no version holds the object' do
      get :history, params: { object_type: 'table', name: 'missing' }
      expect(response).to have_http_status(:success)
      expect(response.body).to include('No version searched holds an object with this name')
    end

    it 'searches every type without an object type' do
      get :history, params: { name: 'v' }
      expect(entries).to eq([[ids[3], :added]])
    end

    it 'escapes the requested name and type' do
      get :history, params: { object_type: '<img src=x>', name: '<script>alert(1)</script>' }
      expect(response.body).not_to match(/<img|<script>alert/)
      expect(response.body).to include('&lt;script&gt;alert(1)&lt;/script&gt;')
    end

    it 'requires a name' do
      expect { get :history }.to raise_error(ActionController::ParameterMissing)
    end

    it 'never reads a ZIP archive' do
      statements = select_statements { get :history, params: { name: 'users' } }
      expect(statements.join("\n")).not_to match(/\.\*|zip_archive/)
    end

    it 'reads only the newest versions that fit into the size limit, and says so' do
      BetterStructureSql::SchemaVersion.where(id: ids[2]).update_all(content_size: described_class::MAX_COMPARE_SIZE)
      statements = select_statements { get :history, params: { object_type: 'table', name: 'users' } }
      expect(statements.grep(/"content"|`content`/).size).to eq(2)
      expect(entries).to eq([[ids[4], :removed]])
      expect(response.body).to include('Searched only the newest 2 of 5 SQL versions')
    end

    it 'reads no more versions than the list shows on a page' do
      stub_const("#{described_class}::PER_PAGE", 3)
      get :history, params: { object_type: 'table', name: 'users' }
      expect(entries).to eq([[ids[4], :removed]])
      expect(response.body).to include('Searched only the newest 3 of 5 SQL versions', 'already in the oldest version searched')
    end

    it 'asks the database for no more than those, however many are stored' do
      statements = select_statements { get :history, params: { name: 'users' } }
      expect(statements.grep(/content_size.* ORDER BY/)).to contain_exactly(include(' LIMIT '))
    end

    it 'skips a version that is too large on its own, and says so' do
      BetterStructureSql::SchemaVersion.where(id: [ids[4], ids[2]]).update_all(content_size: described_class::MAX_COMPARE_SIZE + 1)
      get :history, params: { object_type: 'table', name: 'users' }
      expect(entries).to eq([[ids[3], :changed], [ids[1], :added]])
      expect(response.body.squish).to include('Skipped 2 versions larger than 10 MB. What happened in them is unknown here: a change between the versions before and after them may be theirs')
      expect(response.body).not_to include('Searched only')
      expect(response.body).to include("/schema_versions/compare?from=#{ids[1]}&amp;to=#{ids[3]}")
      expect(response.body.squish).to include("from version ##{ids[1]} to ##{ids[3]}")
    end
  end

  describe 'comparisons at the same time' do
    let(:lock) { described_class.const_get(:PARSING) }

    it 'answers 429 while another one runs, without reading a version' do
      Array.new(2) { |i| create(:schema_version, content: "CREATE TABLE t#{i} (id bigint);") }
      lock.synchronize do
        statements = select_statements do
          [[:compare, {}], [:history, { name: 't1' }]].each do |action, params|
            get(action, params:)
            expect(response).to have_http_status(:too_many_requests)
          end
        end
        expect(statements).to be_empty
        get :index
        expect(response).to have_http_status(:success)
      end
    end

    it 'checks access first' do
      stub_environment('production')
      lock.synchronize { get :compare }
      expect(response).to have_http_status(:forbidden)
    end

    it 'lets the next one in after an error' do
      expect { get :history }.to raise_error(ActionController::ParameterMissing)
      get :compare
      expect(response).to have_http_status(:success)
    end
  end

  describe 'without the schema versions table' do
    let(:connection) { BetterStructureSql::SchemaVersion.connection }

    before do
      # Leave the transaction of the example, if any: PostgreSQL refuses every query after a failed one in it
      DatabaseCleaner.clean
      connection.rename_table(:better_structure_sql_schema_versions, :bss_hidden)
    end

    after { connection.rename_table(:bss_hidden, :better_structure_sql_schema_versions) }

    it 'explains how to create it' do
      [[:index, {}], [:show, { id: 1 }], [:raw, { id: 1 }], [:download, { id: 1 }], [:compare, {}], [:history, { name: 'a' }]].each do |action, params|
        get(action, params:)
        expect(response).to have_http_status(:service_unavailable)
        expect(response.media_type).to eq('text/plain')
        expect(response.body).to include('rails generate better_structure_sql:migration', 'rails db:migrate')
      end
    end
  end

  it 'explains it in a transaction of the host as well, which goes on after the error' do
    connection = BetterStructureSql::SchemaVersion.connection
    connection.transaction(requires_new: true) do
      connection.rename_table(:better_structure_sql_schema_versions, :bss_hidden)
      get :index
      expect(response).to have_http_status(:service_unavailable)
      expect(connection.table_exists?(:bss_hidden)).to be true
      raise ActiveRecord::Rollback
    end
  end

  it 'does not hide other database errors' do
    allow(BetterStructureSql::SchemaVersion).to receive(:count).and_raise(ActiveRecord::StatementInvalid, 'disk full')
    expect { get :index }.to raise_error(ActiveRecord::StatementInvalid, 'disk full')
  end

  it 'responds 404, not with an empty file, when retention deletes a version before its content is read' do
    allow(controller).to(receive(:find_metadata).and_wrap_original { |find, *arguments| find.call(*arguments).tap(&:delete) })

    %i[raw download].product([[], [:multi_file]]).each do |action, traits|
      get action, params: { id: create(:schema_version, *traits).id }
      expect(response).to have_http_status(:not_found)
      expect(response.headers).not_to include('Content-Disposition')
    end
  end

  describe 'GET #raw' do
    context 'with small file (< 8MB)' do
      let(:version) { create_schema_version(content_size: 1000) }

      it 'returns success' do
        get :raw, params: { id: version.id }
        expect(response).to have_http_status(:success)
      end

      it 'sends file with correct content-type' do
        get :raw, params: { id: version.id }
        expect(response.headers['Content-Type']).to eq('text/plain; charset=utf-8')
      end

      it 'sends file with correct disposition' do
        get :raw, params: { id: version.id }
        expect(response.headers['Content-Disposition']).to include('attachment')
        expect(response.headers['Content-Disposition']).to include("schema_version_#{version.id}_sql.txt")
      end

      it 'sends correct content' do
        get :raw, params: { id: version.id }
        expect(response.body.bytesize).to eq(1000)
      end
    end

    context 'with an unexpected stored format_type' do
      let(:version) { create_schema_version(content_size:) }

      before do
        allow_any_format_type
        BetterStructureSql::SchemaVersion.where(id: version.id).update_all(format_type: "sql\"\r\nSet-Cookie: a=b")
      end

      [1000, 9_000_000].each do |size|
        context "with #{size} bytes of content" do
          let(:content_size) { size }

          it 'keeps the stored value out of the Content-Disposition header' do
            get :raw, params: { id: version.id }
            expect(response.headers['Content-Disposition'])
              .to eq("attachment; filename=\"schema_version_#{version.id}_sql.txt\"; " \
                     "filename*=UTF-8''schema_version_#{version.id}_sql.txt")
          end
        end
      end
    end

    context 'with large file (> 8MB)' do
      let(:version) { create_schema_version(content_size: 9_000_000) }

      it 'returns success' do
        get :raw, params: { id: version.id }
        expect(response).to have_http_status(:success)
      end

      it 'streams file with correct headers' do
        get :raw, params: { id: version.id }
        expect(response.headers['Content-Type']).to eq('text/plain; charset=utf-8')
        expect(response.headers['Content-Disposition']).to include('attachment')
        expect(response.headers['Cache-Control']).to eq('no-store')
        expect(response.headers['X-Accel-Buffering']).to eq('no')
      end

      it 'streams correct content' do
        get :raw, params: { id: version.id }
        expect(controller.response_body).to be_a(Enumerator)
        expect(streamed_chunks.sum(&:bytesize)).to eq(9_000_000)
      end

      it 'reads the content from the database in bounded slices' do
        get :raw, params: { id: version.id }
        chunks = streamed_chunks
        expect(chunks.map(&:length)).to eq([described_class::MAX_MEMORY_SIZE, 9_000_000 - described_class::MAX_MEMORY_SIZE])
      end

      # The database scans the content from its start for every slice
      it 'needs no more queries than there are slices' do
        statements = select_statements do
          get :raw, params: { id: version.id }
          streamed_chunks
        end
        expect(statements.grep(/SUBSTR/).size).to eq(2)
      end

      it 'sends the whole text when the recorded size is too small, and ends when it is too large' do
        [1_000, 8_000_000, 90_000_000].each do |content_size|
          version.update_columns(content_size:)
          stub_const("#{described_class}::MAX_MEMORY_SIZE", 4_000_000)
          chunks = controller.send(:content_chunks, version, controller.send(:content_slice, version.id, 1)).to_a
          expect(chunks.sum(&:bytesize)).to eq(9_000_000)
        end
      end

      it 'breaks the download off when the version is deleted meanwhile' do
        get :raw, params: { id: version.id }
        version.delete
        expect { streamed_chunks }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context 'with large multibyte and whitespace-only content' do
      it 'streams it back unchanged' do
        stub_const("#{described_class}::MAX_MEMORY_SIZE", 1000)
        content = "#{"-- h\u00E9llo \u4E16\u754C\n" * 150}#{' ' * 2500}END"
        version = create(:schema_version, content:)
        get :raw, params: { id: version.id }
        expect(streamed_chunks.join).to eq(content)
      end
    end

    context 'with non-existent version' do
      it 'returns 404' do
        get :raw, params: { id: 99_999 }
        expect(response).to have_http_status(:not_found)
      end

      it 'renders error message' do
        get :raw, params: { id: 99_999 }
        expect(response.body).to include('Schema version not found')
      end
    end
  end

  describe 'GET #download' do
    context 'with a single-file SQL version' do
      let(:version) { create(:schema_version) }

      it 'sends an .sql file as a text attachment' do
        get :download, params: { id: version.id }
        expect(response.headers['Content-Type']).to eq('text/plain; charset=utf-8')
        expect(response.headers['Content-Disposition']).to include("attachment; filename=\"schema_version_#{version.id}.sql\"")
        expect(response.body).to eq(version.content)
      end

      it 'does not load the zip_archive column' do
        version
        statements = select_statements { get :download, params: { id: version.id } }
        expect(statements.join("\n")).not_to match(/\.\*|zip_archive/)
      end
    end

    context 'with a single-file Ruby version' do
      it 'sends an .rb file' do
        version = create(:schema_version, format_type: 'rb')
        get :download, params: { id: version.id }
        expect(response.headers['Content-Disposition']).to include("filename=\"schema_version_#{version.id}.rb\"")
      end
    end

    context 'with a large single-file version' do
      it 'streams the content' do
        version = create_schema_version(content_size: 9_000_000)
        get :download, params: { id: version.id }
        expect(response.headers['Content-Disposition']).to include("attachment; filename=\"schema_version_#{version.id}.sql\"")
        expect(streamed_chunks.sum(&:bytesize)).to eq(9_000_000)
      end
    end

    context 'with a multi-file version' do
      let(:zip_archive) { BetterStructureSql::ZipGenerator.create_from_file_map('4_tables/000001.sql' => 'CREATE TABLE a ();') }
      let(:version)     { create(:schema_version, :multi_file, zip_archive:) }

      it 'sends the ZIP archive' do
        get :download, params: { id: version.id }
        expect(response.headers['Content-Type']).to eq('application/zip')
        expect(response.headers['Content-Disposition'])
          .to include("attachment; filename=\"schema_version_#{version.id}_#{version.created_at.to_i}.zip\"")
        expect(response.body.b).to eq(zip_archive.b)
      end

      it 'does not load the content column' do
        version
        statements = select_statements { get :download, params: { id: version.id } }
        expect(statements.join("\n")).not_to match(/\.\*|"content"|`content`/)
      end
    end

    context 'with a corrupt ZIP archive' do
      it 'responds with a clear error instead of sending it' do
        version = create(:schema_version, :multi_file, zip_archive: 'fake zip data')
        get :download, params: { id: version.id }
        expect(response).to have_http_status(:internal_server_error)
        expect(response.body).to eq('Stored ZIP archive is invalid')
      end
    end

    context 'with a multi-file version without a ZIP archive' do
      it 'falls back to the combined content' do
        version = create(:schema_version, :multi_file, zip_archive: nil)
        get :download, params: { id: version.id }
        expect(response.headers['Content-Disposition']).to include("filename=\"schema_version_#{version.id}.sql\"")
        expect(response.body).to eq(version.content)
      end
    end

    context 'with non-existent version' do
      it 'returns 404' do
        get :download, params: { id: 99_999 }
        expect(response).to have_http_status(:not_found)
        expect(response.body).to include('Schema version not found')
      end
    end
  end

  describe 'layout' do
    let(:html) do
      get :index
      response.body
    end

    it 'loads nothing from another host' do
      create(:schema_version)
      get :show, params: { id: BetterStructureSql::SchemaVersion.last.id }
      expect(html + response.body).not_to match(%r{(?:src|href|url\()\s*=?\s*["']?(?:https?:)?//})
    end

    it 'has no inline event handlers or style attributes' do
      create(:schema_version)
      get :show, params: { id: BetterStructureSql::SchemaVersion.last.id }
      expect(html + response.body).not_to match(/\son[a-z]+=|\sstyle=/)
    end

    it 'offers a way past the navigation' do
      expect(html).to include('href="#main-content"', 'id="main-content"')
    end

    it 'asks search engines not to index the schema' do
      expect(html).to include('<meta name="robots" content="noindex, nofollow">')
    end

    it 'titles each page' do
      version = create(:schema_version)
      get :show, params: { id: version.id }
      expect(response.body).to include("<title>Schema version ##{version.id} - BetterStructureSql</title>")
    end
  end

  describe 'size constants' do
    it 'has correct MAX_MEMORY_SIZE' do
      expect(described_class::MAX_MEMORY_SIZE).to eq(8.megabytes)
    end

    it 'has correct MAX_DISPLAY_SIZE' do
      expect(described_class::MAX_DISPLAY_SIZE).to eq(1.megabyte)
    end
  end
end
