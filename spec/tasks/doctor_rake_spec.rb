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

  it 'prints why it cannot check, without a backtrace' do
    allow(BetterStructureSql::Doctor).to receive(:new).and_raise(BetterStructureSql::Error, 'no such adapter')

    expect { expect { Rake::Task['db:schema:doctor'].invoke }.to raise_error(SystemExit) }.to output("Error checking the schema: no such adapter\n").to_stderr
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

      expect { expect { Rake::Task['db:schema:doctor:animals'].invoke }.to raise_error(SystemExit) }
        .to output("Error checking the schema: schema_dump is false\n").to_stderr
    end
  end
end
