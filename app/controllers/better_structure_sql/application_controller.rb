# frozen_string_literal: true

module BetterStructureSql
  # Base controller for BetterStructureSql Rails Engine
  #
  # The web UI exposes the full database schema, so access control fails
  # closed: outside development and test every request is answered with
  # 403 Forbidden until the host application configures one of the following.
  #
  # @example Access check in an initializer
  #   BetterStructureSql::Engine.authenticate_with do |controller|
  #     controller.request.env['warden']&.user&.admin?
  #   end
  #
  # @example Route constraints (Devise shown), declared to the engine
  #   # config/initializers/better_structure_sql.rb
  #   BetterStructureSql::Engine.authentication_handled_by_routes!
  #
  #   # config/routes.rb
  #   authenticate :user, ->(user) { user.admin? } do
  #     mount BetterStructureSql::Engine, at: "/better_structure_sql"
  #   end
  #
  # @example Overriding the hook
  #   BetterStructureSql::ApplicationController.class_eval do
  #     private
  #
  #     def authenticate_access!
  #       head :unauthorized unless current_user&.admin?
  #     end
  #   end
  class ApplicationController < ActionController::Base
    # Response body sent when no access control has been configured
    ACCESS_NOT_CONFIGURED_MESSAGE = <<~MESSAGE
      BetterStructureSql: access to the schema versions UI is not configured.

      This UI exposes your database schema, so outside development and test it
      is disabled until the application declares how access is controlled.
      Add one of these to config/initializers/better_structure_sql.rb:

        # 1. Check access in the engine
        BetterStructureSql::Engine.authenticate_with do |controller|
          controller.request.env['warden']&.user&.admin?
        end

        # 2. The routes mounting the engine already restrict access
        #    (Devise `authenticate`, a `constraints` block, ...)
        BetterStructureSql::Engine.authentication_handled_by_routes!
    MESSAGE

    # Shown while the schema versions table does not exist
    MISSING_TABLE_MESSAGE = <<~MESSAGE.freeze
      The table #{SchemaVersion.table_name} does not exist in this database. Create it, then store a version:

        rails generate better_structure_sql:migration
        rails db:migrate
        rails db:schema:store
    MESSAGE

    # Environments where the UI is open when no access control is configured
    LOCAL_ENVIRONMENTS = %w[development test].freeze

    layout 'better_structure_sql/application'

    protect_from_forgery with: :exception

    before_action :authenticate_access!
    # Schema dumps are sensitive: keep them out of browser and proxy caches
    before_action :no_store
    before_action :send_own_security_policy
    around_action :spare_transaction_of_host

    rescue_from ActiveRecord::RecordNotFound, with: :render_not_found
    rescue_from ActiveRecord::StatementInvalid, with: :explain_missing_table

    private

    # Authentication hook for engine access control
    #
    # Runs the check registered with {Engine.authenticate_with}. Without one,
    # access is open only in development and test, or when the host declared
    # {Engine.authentication_handled_by_routes!}. May be overridden by the
    # host application.
    #
    # @return [void]
    def authenticate_access!
      authenticator = Engine.authenticator
      return run_authenticator(authenticator) if authenticator
      return if Engine.authentication_handled_by_routes? || local_environment?

      deny_unconfigured_access
    end

    def run_authenticator(authenticator)
      return if authenticator.call(self) || performed?

      render plain: 'Forbidden', status: :forbidden
    end

    def local_environment?
      LOCAL_ENVIRONMENTS.include?(Rails.env.to_s)
    end

    def deny_unconfigured_access
      logger&.error('[BetterStructureSql] Request denied: engine access control is not configured')
      render plain: ACCESS_NOT_CONFIGURED_MESSAGE, status: :forbidden
    end

    # Allows the style and script in the pages and what comes from the same host,
    # nothing else. Written as a header, not through Rails' policy, so that the
    # application's cannot weaken it (report-only, script-src-elem) or block the
    # pages, and API-only applications, which lack the middleware, send it too
    def send_own_security_policy
      # The views ask the request for the nonce. The application's generator may be
      # missing, or built on the session id, which is empty before the first login.
      # A middleware may have called it already, and the request keeps the result
      request.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
      request.delete_header(ActionDispatch::ContentSecurityPolicy::Request::NONCE)
      nonce = request.content_security_policy_nonce

      response.headers['Content-Security-Policy'] =
        "default-src 'self'; script-src 'self' 'nonce-#{nonce}'; style-src 'self' 'nonce-#{nonce}'; " \
        "form-action 'self'; frame-ancestors 'self'; object-src 'none'; base-uri 'none'"
    end

    # A failing query ends a transaction on PostgreSQL. One that the host has open around the request, with
    # work of its own in it, goes on
    def spare_transaction_of_host(&)
      return yield unless BetterStructureSql.connection(SchemaVersion).transaction_open?

      SchemaVersion.transaction(requires_new: true, &)
    end

    def render_not_found
      render_problem 'Schema version not found', 'It never existed, or it was deleted: config.schema_versions_limit says how many are kept.',
                     status: :not_found
    end

    def explain_missing_table(error)
      raise error if BetterStructureSql.connection(SchemaVersion).table_exists?(SchemaVersion.table_name)

      render_problem 'No schema versions table', MISSING_TABLE_MESSAGE, status: :service_unavailable
    end

    # A page for browsers. Other clients accept anything, and get the first format: text
    def render_problem(title, text, status:)
      respond_to do |format|
        format.text { render plain: "#{title}\n\n#{text}", status: }
        format.html { render 'better_structure_sql/application/problem', locals: { title:, text: }, status: }
        format.any { render plain: "#{title}\n\n#{text}", status: }
      end
    end
  end
end
