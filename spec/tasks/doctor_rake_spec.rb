# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'better_structure_sql/tasks'

RSpec.describe 'db:schema:doctor' do
  let(:databases) { [] } # names in config/database.yml, when there are several
  let(:findings)  { [] }

  around do |example|
    original_rake = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    Rake::Task.define_task('db:load_config')
    example.run
  ensure
    Rake.application = original_rake
  end

  before do
    allow(BetterStructureSql::Tasks).to receive(:database_names).and_return(databases)
    allow(BetterStructureSql::Doctor).to receive(:new).and_return(instance_double(BetterStructureSql::Doctor, findings:))
    2.times { load File.expand_path('../../lib/tasks/better_structure_sql_doctor.rake', __dir__) }
  end

  def finding(severity)
    BetterStructureSql::Doctor::Finding.new(severity:, message: "#{severity} message", fix: "#{severity} fix")
  end

  def expect_exit(status, output)
    expect { Rake::Task['db:schema:doctor'].invoke }
      .to raise_error(SystemExit) { |error| expect(error.status).to eq(status) }.and output(output).to_stdout
  end

  # The status that says that nothing was checked, as in db:schema:verify
  def expect_no_check(reason, task: 'db:schema:doctor')
    expect { Rake::Task[task].invoke }
      .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }.and output("Could not check the schema: #{reason}\n").to_stderr.and output('').to_stdout
  end

  it 'prints one line when everything is fine' do
    expect { Rake::Task['db:schema:doctor'].invoke }.to output("No problems found\n").to_stdout
  end

  context 'with findings of every severity' do
    let(:findings) { %i[error warning warning info].map { |severity| finding(severity) } }

    it 'prints them in groups, a shared fix once, and fails' do
      expect_exit(1, <<~TEXT)
        Errors (1)
          * error message
            To do: error fix

        Warnings (2)
          * warning message
          * warning message
            To do: warning fix

        Left out on purpose (1)
          * info message
            To do: info fix

      TEXT
    end
  end

  context 'without errors' do
    let(:findings) { [finding(:warning)] }

    it 'fails with STRICT=1 only' do
      expect { Rake::Task['db:schema:doctor'].invoke }.to output(/warning message/).to_stdout

      Rake::Task['db:schema:doctor'].reenable
      stub_const('ENV', ENV.to_h.merge('STRICT' => '1'))
      expect_exit(1, /warning message/)
    end
  end

  context 'with infos only' do
    let(:findings) { [finding(:info)] }

    it 'succeeds with STRICT=1' do
      stub_const('ENV', ENV.to_h.merge('STRICT' => '1'))

      expect { Rake::Task['db:schema:doctor'].invoke }.to output(/info message/).to_stdout
    end
  end

  {
    'no database' => ActiveRecord::NoDatabaseError,
    'no server' => ActiveRecord::ConnectionNotEstablished,
    'a query that was cancelled' => ActiveRecord::QueryCanceled,
    'a lock' => ActiveRecord::LockWaitTimeout,
    'a missing privilege' => ActiveRecord::StatementInvalid,
    'an error of the gem' => BetterStructureSql::IntrospectionError
  }.each do |what, error|
    it "exits 2 on #{what} and prints why, without a backtrace" do
      allow(BetterStructureSql::Doctor).to receive(:new).and_raise(error, 'no answer')

      expect_no_check('no answer')
    end
  end

  it 'exits 2 on a wrong configuration, whatever else there would be to find' do
    allow(BetterStructureSql::Doctor).to receive(:new).and_call_original
    allow(BetterStructureSql).to receive(:configuration).and_return(BetterStructureSql::Configuration.new.tap { |config| config.output_path = ' ' })

    expect_no_check(%(config.output_path cannot be blank (use a path such as "db/structure.sql"), got " "))
  end

  it 'exits 2 on a bug as well, with its backtrace' do
    allow(BetterStructureSql::Doctor).to receive(:new).and_raise(NoMethodError, 'undefined method x')

    expect { Rake::Task['db:schema:doctor'].invoke }
      .to raise_error(SystemExit) { |error| expect(error.status).to eq(2) }.and output(/\ACould not check the schema: .*undefined method x \(NoMethodError\)\n.*\tfrom /m).to_stderr
  end

  context 'with several databases' do
    let(:databases) { %w[primary animals] }

    it 'checks the named one' do
      config = instance_double(BetterStructureSql::Configuration)
      allow(BetterStructureSql::Tasks).to receive(:with_database).with('animals').and_yield(config, :connection)

      expect { Rake::Task['db:schema:doctor:animals'].invoke }.to output(/No problems found/).to_stdout
      expect(BetterStructureSql::Doctor).to have_received(:new).with(config, :connection)
    end

    it 'prints why it cannot reach the named one, without a backtrace' do
      allow(BetterStructureSql::Tasks).to receive(:with_database).and_raise(BetterStructureSql::ConfigurationError, 'schema_dump is false')

      expect_no_check('schema_dump is false', task: 'db:schema:doctor:animals')
    end
  end
end
