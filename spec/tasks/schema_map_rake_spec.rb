# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'

RSpec.describe 'db:schema:map' do
  let(:temp_dir) { Pathname.new(Dir.mktmpdir) }

  around do |example|
    original_rake = Rake.application
    original_env = ENV.to_h
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    2.times { load File.expand_path('../../lib/tasks/better_structure_sql_map.rake', __dir__) }
    example.run
  ensure
    Rake.application = original_rake
    ENV.replace(original_env)
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    ActiveRecord::Base.connection.create_table(:map_people) { |t| t.string :name, null: false }
    ENV['TABLES'] = 'map_people'
  end

  def invoke
    Rake::Task['db:schema:map'].invoke
  end

  it 'prints the map once' do
    expect { invoke }.to output(/\A# Schema map\n.*^- \*\*map_people\*\*: id\* \w+, name! varchar\n\n## Relations\n\nNone\n\z/m).to_stdout
  end

  it 'writes the map to OUT' do
    ENV['OUT'] = 'schema_map.md'

    expect { invoke }.to output("Schema map written to schema_map.md\n").to_stdout
    expect(temp_dir.join('schema_map.md').read).to start_with("# Schema map\n").and include('**map_people**')
  end

  it 'creates the directory of OUT, and says why it cannot write there' do
    ENV['OUT'] = 'docs/schema/map.md'
    expect { invoke }.to output("Schema map written to docs/schema/map.md\n").to_stdout
    expect(temp_dir.join('docs/schema/map.md').read).to start_with("# Schema map\n")

    ENV['OUT'] = 'docs'
    Rake::Task['db:schema:map'].reenable
    expect { invoke }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      .and output(/\AError mapping the schema: Is a directory/).to_stderr
  end

  it 'fails with the name of an unknown table' do
    ENV['TABLES'] = 'map_people, nope'

    expect { invoke }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      .and output("Error mapping the schema: Unknown table: nope\n").to_stderr
  end
end
