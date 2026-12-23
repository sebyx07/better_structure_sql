# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'tmpdir'

# Loading ActiveRecord::Base, ActionController::Base or ActiveJob::Base while Bundler requires the gem
# makes Rails ignore the settings of config/initializers for them, without a word. Only a process that
# has loaded nothing yet can tell.
RSpec.describe 'Booting a Rails application with the gem' do
  # Runs the script in a new Ruby process and returns the object it prints last, as JSON.
  # Without DATABASE_URL and PRIMARY_DATABASE_URL: Rails would let them replace the application's own database.
  def fresh_process(script)
    lib = File.expand_path('../../lib', __dir__)
    output, status = Open3.capture2({ 'RAILS_ENV' => 'test', 'DATABASE_URL' => nil, 'PRIMARY_DATABASE_URL' => nil }, RbConfig.ruby, '-W0', '-I', lib, '-e', script)
    raise "exit status #{status.exitstatus}: #{output}" unless status.success?

    JSON.parse(output.lines.last)
  end

  let(:require_frameworks) do
    <<~RUBY
      require 'json'
      require 'rails'
      require 'active_record/railtie'
      require 'action_controller/railtie'
      require 'active_job/railtie'
      loaded = []
      %i[active_record action_controller active_job].each { |name| ActiveSupport.on_load(name) { loaded << name } }
      require 'better_structure_sql'
    RUBY
  end

  it 'loads no framework base class when the gem is required' do
    result = fresh_process("#{require_frameworks}\nputs JSON.generate(loaded:, engine: defined?(BetterStructureSql::Engine))")

    expect(result).to eq('loaded' => [], 'engine' => 'constant')
  end

  it 'keeps the config.active_record settings of the application initializers' do
    Dir.mktmpdir do |root|
      initializers = File.join(root, 'config/initializers')
      FileUtils.mkdir_p(initializers)
      File.write(File.join(root, 'config/database.yml'), "test: { adapter: sqlite3, database: ':memory:' }\n")
      File.write(File.join(initializers, 'better_structure_sql.rb'), <<~RUBY)
        BetterStructureSql.configure do |config|
          config.replace_default_dump = true
          config.replace_default_load = true
          config.output_path = Rails.root.join('db', 'structure')
        end
      RUBY
      File.write(File.join(initializers, 'framework_defaults.rb'), <<~RUBY)
        Rails.application.config.active_record.belongs_to_required_by_default = :from_initializer
      RUBY

      result = fresh_process(<<~RUBY)
        #{require_frameworks}
        class HostApplication < Rails::Application
          config.root = #{root.inspect}
          config.eager_load = false
          config.logger = Logger.new(nil)
          config.secret_key_base = 'test'
        end
        HostApplication.initialize!
        puts JSON.generate(setting: ActiveRecord::Base.belongs_to_required_by_default, output_path: BetterStructureSql.configuration.output_path)
      RUBY

      expect(result).to eq('setting' => 'from_initializer', 'output_path' => File.join(root, 'db/structure'))
    end
  end

  # Rails builds its watchers from config.watchable_files when it has booted, after the after_initialize callbacks
  it 'reloads a running development server when the dump at a custom path changes' do
    Dir.mktmpdir do |root|
      %w[config/initializers db].each { |directory| FileUtils.mkdir_p(File.join(root, directory)) }
      File.write(File.join(root, 'config/database.yml'), "test: { adapter: sqlite3, database: ':memory:' }\n")
      File.write(File.join(root, 'db/custom.sql'), "CREATE TABLE a (id bigint);\n")
      File.write(File.join(root, 'config/initializers/better_structure_sql.rb'), <<~RUBY)
        BetterStructureSql.configure do |config|
          config.replace_default_dump = true
          config.output_path = 'db/custom.sql'
        end
      RUBY

      result = fresh_process(<<~RUBY)
        #{require_frameworks}
        class HostApplication < Rails::Application
          config.root = #{root.inspect}
          config.eager_load = false
          config.enable_reloading = true
          config.logger = Logger.new(nil)
          config.secret_key_base = 'test'
        end
        HostApplication.initialize!
        updated = -> { Rails.application.reloaders.any?(&:updated?) }
        before = updated.call
        File.write(#{File.join(root, 'db/custom.sql').inspect}, 'CREATE TABLE b (id bigint);')
        puts JSON.generate(before:, after: updated.call)
      RUBY

      expect(result).to eq('before' => false, 'after' => true)
    end
  end

  # With :disallowed, ActiveRecord::Base.connection raises (Rails 7.2 and newer). Without include_all_helpers
  # a controller has the helper of its own name only
  it 'works in an application that forbids permanent connection checkouts and includes no helpers by itself' do
    skip 'needs config.active_record.permanent_connection_checkout (Rails 7.2)' unless ActiveRecord.respond_to?(:permanent_connection_checkout=)

    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'config'))
      File.write(File.join(root, 'config/database.yml'), "test: { adapter: sqlite3, database: 'db/test.sqlite3' }\n")
      File.write(File.join(root, 'config/routes.rb'), <<~RUBY)
        Rails.application.routes.draw { mount BetterStructureSql::Engine, at: '/schema' }
      RUBY

      result = fresh_process(<<~RUBY)
        #{require_frameworks}
        require 'rails/generators'
        class HostApplication < Rails::Application
          config.root = #{root.inspect}
          config.eager_load = false
          config.logger = Logger.new(nil)
          config.secret_key_base = 'test'
          config.active_record.permanent_connection_checkout = :disallowed
          config.action_controller.include_all_helpers = false
        end
        BetterStructureSql.configure do |config|
          config.replace_default_dump = true
          config.replace_default_load = true
          config.enable_schema_versions = true
        end
        HostApplication.initialize!
        Rails::Generators.invoke('better_structure_sql:migration', ['--quiet'], destination_root: Rails.root.to_s)
        Rails.application.load_tasks

        failures = {}
        step = lambda do |name, &work|
          # As in a new process: Rails raises only in a thread that holds no connection yet
          ActiveRecord::Base.release_connection
          ActiveRecord::Base.connection_pool.disconnect!
          work.call
        rescue SystemExit, StandardError => e
          failures[name] = e.message unless e.is_a?(SystemExit) && e.success?
        end
        run = lambda do |*tasks|
          tasks.each do |task|
            Rake::Task.tasks.each(&:reenable)
            step.call(task) { Rake.application.invoke_task(task) }
          end
        end
        visit = lambda do |page|
          status = nil
          step.call(page) { status = ActionDispatch::Integration::Session.new(Rails.application).get("/schema/schema_versions\#{page}") }
          failures[page] ||= status unless status == 200
        end

        run.call('db:migrate', 'db:schema:store')
        ActiveRecord::Base.with_connection { |connection| connection.create_table(:users) }
        run.call('db:schema:dump_better', 'db:schema:store', 'db:schema:versions', 'db:schema:verify', 'db:schema:cleanup')
        run.call('db:schema:diff[2,current]', 'db:schema:history[users]', 'db:schema:map', 'db:schema:doctor')
        ['', '/1', '/compare', '/history?name=users'].each(&visit)
        run.call('db:drop', 'db:test:prepare', 'db:drop', 'db:create', 'db:schema:load_better')
        loaded = ActiveRecord::Base.with_connection { |connection| connection.table_exists?('users') }
        puts JSON.generate(failures:, loaded:)
      RUBY

      expect(result).to eq('failures' => {}, 'loaded' => true)
    end
  end
end
