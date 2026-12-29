# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'rails/generators'
require 'generators/better_structure_sql/install_generator'

RSpec.describe BetterStructureSql::Generators::InstallGenerator do
  let(:app)           { Pathname.new(Dir.mktmpdir) }
  let(:initializer)   { app.join('config/initializers/better_structure_sql.rb') }
  let(:template)      { File.read(File.join(described_class.source_root, 'better_structure_sql.rb')) }
  let(:configuration) { BetterStructureSql::Configuration.new }

  after { FileUtils.rm_rf(app) }

  # Returns what the generator printed. A question would wait on stdin: there is none to answer it.
  def install(*arguments, behavior: :invoke)
    original_stdout = $stdout
    original_stdin = $stdin
    $stdout = output = StringIO.new
    $stdin = StringIO.new
    described_class.start(arguments, destination_root: app.to_s, behavior:)
    output.string
  ensure
    $stdout = original_stdout
    $stdin = original_stdin
  end

  def migrations
    app.glob('db/migrate/*_create_better_structure_sql_schema_versions.rb')
  end

  # Runs an initializer the way Rails does, against a configuration of its own
  def configure(source)
    original = BetterStructureSql.configuration
    BetterStructureSql.configuration = configuration
    eval(source) # rubocop:disable Security/Eval -- the file under test is Ruby source
    configuration
  ensure
    BetterStructureSql.configuration = original
  end

  describe 'the initializer' do
    it 'makes Rails dump and load through the gem, gives each object a file, and changes no other default' do
      install

      configured = configure(initializer.read)
      defaults = BetterStructureSql::Configuration.new
      changed = configured.instance_variables.reject do |name|
        configured.instance_variable_get(name) == defaults.instance_variable_get(name)
      end

      expect(changed).to contain_exactly(:@replace_default_dump, :@replace_default_load, :@file_layout)
      expect(configured).to have_attributes(replace_default_dump: true, replace_default_load: true, file_layout: :per_object)
      expect { configured.validate! }.not_to raise_error
    end

    it 'shows only options that exist, each with a valid value that is not the default' do
      examples = template.scan(/^  # (config\.(\w+) = .*)$/)
      defaults = BetterStructureSql::Configuration.new

      examples.each do |line, option|
        configured = configure("BetterStructureSql.configure { |config| #{line}\n }")

        expect(configured.public_send(option)).not_to eq(defaults.public_send(option)), "#{option} repeats its default"
        expect { configured.validate! }.not_to raise_error
      end
    end

    it 'lists every kind of object a dump can leave out' do
      kinds = BetterStructureSql::Configuration.new.instance_variables.grep(/\A@include_/).map { |name| name.to_s.delete_prefix('@') }

      expect(template.scan(/config\.(include_\w+) = false/).flatten).to match_array(kinds)
    end

    it 'says how to open the web UI' do
      expect(template).to include('BetterStructureSql::Engine.authenticate_with', 'BetterStructureSql::Engine.authentication_handled_by_routes!')
    end
  end

  describe 'the schema versions table' do
    it 'is left out by default' do
      install

      expect(migrations).to be_empty
      expect(configure(initializer.read).enable_schema_versions).to be false
    end

    it 'comes with --schema-versions, which also turns the option on' do
      install('--schema-versions')

      expect(migrations.size).to eq(1)
      expect(configure(initializer.read).enable_schema_versions).to be true
    end

    it 'can be added by a second run, which keeps the rest of the initializer' do
      install
      initializer.write(initializer.read.sub("'db/structure.sql'", "'db/schema'"))
      install('--schema-versions')

      expect(migrations.size).to eq(1)
      expect(configure(initializer.read)).to have_attributes(enable_schema_versions: true, output_path: 'db/schema')
    end
  end

  describe '--schema-versions with an initializer that does not mention the option' do
    before do
      initializer.dirname.mkpath
      initializer.write("BetterStructureSql.configure do |config|\n#{line}end\n")
    end

    let(:line) { '' }

    it 'prints the line to add instead of claiming a change' do
      output = install('--schema-versions')

      expect(output).to include("Schema versions are still off. Set this in #{described_class::INITIALIZER}:\n  config.enable_schema_versions = true\n")
      expect(output).not_to include('gsub')
      expect(initializer.read).not_to include('enable_schema_versions')
    end

    context 'when it turns the option off' do
      let(:line) { "  config.enable_schema_versions = false\n" }

      it 'prints the line and keeps the choice' do
        expect(install('--schema-versions')).to include('Schema versions are still off.')
        expect(configure(initializer.read).enable_schema_versions).to be false
      end
    end

    context 'when it already turns the option on' do
      let(:line) { "  config.enable_schema_versions = !Rails.env.test?\n" }

      it 'has nothing to add' do
        expect(install('--schema-versions')).not_to include('Schema versions are still off', 'gsub')
      end
    end
  end

  it 'does not talk about the option when the initializer turns it on' do
    expect(install('--schema-versions')).not_to include('still off')
  end

  it 'changes nothing when it runs again, edited files included' do
    install('--schema-versions')
    initializer.write("# edited\n")
    migrations.first.write("# edited\n")

    expect(install('--schema-versions')).to include('skip')
    expect(initializer.read).to eq("# edited\n")
    expect(migrations.map(&:read)).to eq(["# edited\n"])
  end

  # The files of its schema directory would all get other names
  it 'does not change the file layout of an application that has an initializer' do
    initializer.dirname.mkpath
    initializer.write("BetterStructureSql.configure do |config|\n  config.output_path = 'db/schema'\nend\n")

    expect { install }.not_to change(initializer, :read)
    expect(configure(initializer.read).file_layout).to eq(:chunked)
  end

  it 'prints the next two commands' do
    expect(install.scan(%r{bin/rails \S+})).to eq(['bin/rails db:migrate', 'bin/rails db:test:prepare'])
  end

  it 'mentions a db/schema.rb that Rails stops reading' do
    expect(install).not_to include('schema.rb')

    app.join('db').mkpath
    app.join('db/schema.rb').write('')

    expect(install).to include('no longer reads db/schema.rb')
  end

  it 'does not advise to delete a db/schema.rb that an edited initializer may still use' do
    app.join('db').mkpath
    app.join('db/schema.rb').write('')
    install
    initializer.write(initializer.read.sub("'db/structure.sql'", "'db/schema.rb'"))

    expect(install).not_to include('no longer reads db/schema.rb')
  end

  it 'removes what it created on rails destroy' do
    [[], ['--schema-versions']].each do |options|
      install(*options)
      install(*options, behavior: :revoke)

      expect(initializer).not_to exist
      expect(migrations).to be_empty
    end
  end

  it 'keeps an initializer it did not write, or that was edited, on rails destroy' do
    initializer.dirname.mkpath
    initializer.write("# written by hand\n")
    install

    expect(install(behavior: :revoke)).to include('keep', described_class::INITIALIZER)
    expect(initializer.read).to eq("# written by hand\n")
  end

  it 'keeps a migration that was edited on rails destroy, but not one of another Rails version' do
    install('--schema-versions')
    path = app.join('db/migrate', migrations.first)
    path.write(path.read.sub(/Migration\[[\d.]+\]/, 'Migration[7.0]').sub('def change', "def change\n    # ours"))

    expect(install('--schema-versions', behavior: :revoke)).to match(/keep.*create_better_structure_sql_schema_versions\.rb \(edited\)/)
    expect(path).to exist

    path.write(path.read.sub("\n    # ours", ''))
    install('--schema-versions', behavior: :revoke)
    expect(migrations).to be_empty
  end
end
