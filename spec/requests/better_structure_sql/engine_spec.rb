# frozen_string_literal: true

require 'rails_helper'

# Exercises the engine through the full middleware stack, mounted under a
# custom path and route name like a host application would.
RSpec.describe 'BetterStructureSql::Engine mounted in a host app', type: :request do
  before(:all) do
    Rails.application.routes.draw do
      mount BetterStructureSql::Engine, at: '/admin/schema', as: 'schema_ui'
    end
  end

  after do
    BetterStructureSql::Engine.reset_authentication!
    BetterStructureSql::SchemaVersion.delete_all
  end

  it 'renders links relative to the mount point, whatever the mount is named' do
    version = create(:schema_version)
    get '/admin/schema'
    expect(response).to have_http_status(:success)
    expect(response.body).to include(%(href="/admin/schema/schema_versions/#{version.id}"))
    expect(response.body).to include(%(href="/admin/schema/schema_versions/#{version.id}/download"))
  end

  it 'renders the show page with security headers' do
    version = create(:schema_version)
    get "/admin/schema/schema_versions/#{version.id}"
    expect(response).to have_http_status(:success)
    expect(response.headers['Cache-Control']).to eq('no-store')
    expect(response.headers['X-Content-Type-Options']).to eq('nosniff')
  end

  it 'streams large downloads completely' do
    content = "#{'CREATE TABLE t (id bigint);' * 350_000}\n"
    version = create(:schema_version, content:)
    get "/admin/schema/schema_versions/#{version.id}/download"
    expect(response.headers['Content-Type']).to eq('text/plain; charset=utf-8')
    expect(response.headers['Content-Disposition']).to start_with("attachment; filename=\"schema_version_#{version.id}.sql\"")
    expect(response.headers['Cache-Control']).to eq('no-store')
    expect(response.body).to eq(content)
  end

  # The whole stack: Rails caches the results of queries during a request, and Rack::ETag may read the body first
  it 'streams a large version slice by slice, and keeps none of them in memory' do
    stub_const('BetterStructureSql::SchemaVersionsController::MAX_MEMORY_SIZE', 1000)
    version = create(:schema_version, content: 'x' * 3500)
    slices = 0
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |event| slices += 1 if event.payload[:sql].include?('SUBSTR') }

    _, headers, body = Rails.application.call(Rack::MockRequest.env_for("/admin/schema/schema_versions/#{version.id}/raw"))
    progress = body.enum_for(:each).map { |chunk| [chunk.size, slices, BetterStructureSql::SchemaVersion.connection.query_cache.size] }
    body.close

    expect(progress.map { |size, read, _| [size, read] }).to eq([[1000, 1], [1000, 2], [1000, 3], [500, 4]])
    expect(progress.map(&:last).uniq.size).to eq(1)
    expect(headers.transform_keys(&:downcase)).to include('last-modified' => version.created_at.httpdate, 'cache-control' => 'no-store')
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  it 'responds 404, not with a broken download, when retention deletes a large version before its content is read' do
    stub_const('BetterStructureSql::SchemaVersionsController::MAX_MEMORY_SIZE', 1000)
    version = create(:schema_version, content: 'x' * 3500)
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
      next unless event.payload[:sql].match?(/\ASELECT.*schema_versions/)

      ActiveSupport::Notifications.unsubscribe(subscriber)
      version.delete
    end

    status, headers, body = Rails.application.call(Rack::MockRequest.env_for("/admin/schema/schema_versions/#{version.id}/raw", 'HTTP_ACCEPT' => '*/*'))
    expect([status, body.enum_for(:each).to_a.join]).to match([404, start_with('Schema version not found')])
    expect(headers.transform_keys(&:downcase)).not_to include('content-disposition')
    body.close
  end

  it 'responds 404 for unknown and malformed ids' do
    get '/admin/schema/schema_versions/999999'
    expect(response).to have_http_status(:not_found)
    get '/admin/schema/schema_versions/abc/raw'
    expect(response).to have_http_status(:not_found)
  end

  it 'compares the versions picked on the list' do
    from = create(:schema_version, content: 'CREATE TABLE a (id bigint);')
    to = create(:schema_version, content: 'CREATE TABLE b (id bigint);')
    get "/admin/schema/schema_versions/compare?from=#{from.id}&to=#{to.id}"
    expect(response).to have_http_status(:success)
    expect(response.body).to include("href=\"/admin/schema/schema_versions/compare?from=#{to.id}&amp;to=#{from.id}\"")
    expect(response.headers['Cache-Control']).to eq('no-store')
  end

  describe 'Content-Security-Policy' do
    def nonces(html)
      html.scan(/<(?:style|script)([^>]*)>/).map { |(attributes)| attributes[/nonce="([^"]+)"/, 1] }
    end

    let(:version) { create(:schema_version) }

    # Every directive the engine sends, whatever the host does
    def engine_policy(nonce)
      "default-src 'self'; script-src 'self' 'nonce-#{nonce}'; style-src 'self' 'nonce-#{nonce}'; " \
        "form-action 'self'; frame-ancestors 'self'; object-src 'none'; base-uri 'none'"
    end

    def expect_engine_policy
      nonce = nonces(response.body).uniq.sole
      expect(nonce).to be_present
      expect(response.headers['Content-Security-Policy']).to eq(engine_policy(nonce))
      expect(response.headers).not_to include('Content-Security-Policy-Report-Only')
    end

    def configure_host(settings)
      env_config = Rails.application.env_config.merge(settings.transform_keys { |key| "action_dispatch.content_security_policy#{key}" })
      allow(Rails.application).to receive(:env_config).and_return(env_config)
    end

    it 'allows only what is in the page or comes from the same host' do
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end

    it 'comes with downloads and errors too' do
      ["#{version.id}/raw", "#{version.id}/download", '999999', 'compare?from=x'].each do |path|
        get "/admin/schema/schema_versions/#{path}"
        expect(response.headers['Content-Security-Policy']).to start_with("default-src 'self'; script-src 'self' 'nonce-")
      end
    end

    it 'uses a new nonce for every response' do
      seen = Array.new(2) { nonces(get('/admin/schema') && response.body).first }
      expect(seen.uniq.size).to eq(2)
    end

    it 'is enforced in a host that only reports violations' do
      configure_host('' => ActionDispatch::ContentSecurityPolicy.new { |policy| policy.default_src :self }, '_report_only' => true)
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end

    it 'takes over nothing from the policy of the host' do
      host = ActionDispatch::ContentSecurityPolicy.new do |policy|
        policy.default_src :none
        policy.script_src_elem :self, :unsafe_inline, :https
        policy.script_src_attr :unsafe_inline
        policy.style_src_elem :self
        policy.style_src_attr :unsafe_inline
        policy.img_src :https
      end
      configure_host('' => host)
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end

    it 'does not depend on the nonce of the host, which can be empty before the first login' do
      configure_host('_nonce_generator' => ->(request) { request.session.id.to_s }, '_nonce_directives' => %w[script-src])
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end

    it 'does not depend on a nonce a middleware of the host asked for before' do
      configure_host('_nonce_generator' => ->(request) { request.session.id.to_s }, '_nonce_directives' => %w[script-src])
      allow_any_instance_of(ActionDispatch::ContentSecurityPolicy::Middleware).to receive(:call) do |middleware, env|
        expect(ActionDispatch::Request.new(env).content_security_policy_nonce).to eq('')
        middleware.instance_variable_get(:@app).call(env)
      end
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end

    # config.api_only leaves the middleware out that writes the header
    it 'is sent without the middleware of Rails' do
      allow_any_instance_of(ActionDispatch::ContentSecurityPolicy::Middleware).to receive(:call) do |middleware, env|
        middleware.instance_variable_get(:@app).call(env)
      end
      get "/admin/schema/schema_versions/#{version.id}"
      expect_engine_policy
    end
  end

  # ActionDispatch::Flash, which gives requests a flash, is not loaded with config.api_only
  it 'renders in an API-only host app' do
    version = create(:schema_version)
    allow_any_instance_of(BetterStructureSql::SchemaVersionsController).to receive(:flash).and_raise(NoMethodError)
    ['', "/schema_versions/#{version.id}", '/schema_versions/compare'].each do |path|
      get "/admin/schema#{path}"
      expect(response).to have_http_status(:success)
    end
  end

  # permanent_connection_checkout = :disallowed raises only while no connection is leased, which specs always have
  it 'never calls Model.connection, which a host on Rails 7.2 can forbid' do
    skip 'Rails 7.1 has only Model.connection' unless ActiveRecord::Base.respond_to?(:lease_connection)
    id = Array.new(2) { |number| create(:schema_version, content: "CREATE TABLE t#{number} (id bigint);").id }.first

    RSpec::Mocks.with_temporary_scope do
      [ActiveRecord::Base, BetterStructureSql::SchemaVersion].each do |model|
        allow(model).to receive(:connection).and_raise(ActiveRecord::ActiveRecordError, 'disallowed')
      end
      ['', "/#{id}", "/#{id}/raw", "/#{id}/download", '/compare', '/history?name=t0'].each do |path|
        get "/admin/schema/schema_versions#{path}"
        expect(response).to have_http_status(:success)
      end
    end
  end

  it 'fails closed in production until access control is configured' do
    version = create(:schema_version)
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('production'))

    get "/admin/schema/schema_versions/#{version.id}/raw"
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include('CREATE TABLE')

    BetterStructureSql::Engine.authenticate_with { |controller| controller.request.headers['X-Admin'] == 'yes' }
    get "/admin/schema/schema_versions/#{version.id}/raw", headers: { 'X-Admin' => 'yes' }
    expect(response).to have_http_status(:success)
  end
end
