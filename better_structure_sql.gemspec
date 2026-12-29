# frozen_string_literal: true

require_relative 'lib/better_structure_sql/version'

Gem::Specification.new do |spec|
  spec.name = 'better_structure_sql'
  spec.version = BetterStructureSql::VERSION
  spec.authors = ['sebyx07']
  spec.email = ['sebyx07.pro@gmail.com']

  spec.summary = 'Deterministic structure.sql dumps for Rails on PostgreSQL, MySQL, MariaDB and SQLite, in pure Ruby'
  spec.description = <<~DESC
    Dumps and loads the database schema of a Rails application over the connection it already has,
    without pg_dump, mysqldump or sqlite3. The same schema gives the same bytes on every machine.
    Writes one file, or a directory with a file per object. Can store versions of the schema in the
    database and show them in a web UI.
  DESC
  spec.homepage = 'https://sebyx07.github.io/better_structure_sql/'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 3.3'

  spec.metadata['homepage_uri'] = spec.homepage
  spec.metadata['source_code_uri'] = 'https://github.com/sebyx07/better_structure_sql'
  spec.metadata['documentation_uri'] = "#{spec.homepage}getting-started/"
  spec.metadata['changelog_uri'] = 'https://github.com/sebyx07/better_structure_sql/blob/main/CHANGELOG.md'
  spec.metadata['bug_tracker_uri'] = 'https://github.com/sebyx07/better_structure_sql/issues'
  spec.metadata['rubygems_mfa_required'] = 'true'

  # config/database.yml is the spec suite's and CLAUDE.md files are for the repository's agents
  shipped = ['lib/**/*', 'app/**/*', 'exe/*', 'config/routes.rb', 'LICENSE', 'README.md', 'CHANGELOG.md', 'docs/changelog/*.md']
  internal = %w[CLAUDE.md unreleased.md]
  spec.files = Dir[*shipped, base: __dir__].reject do |file|
    File.directory?(File.join(__dir__, file)) || internal.include?(File.basename(file))
  end
  spec.bindir = 'exe'
  spec.executables = ['better_structure_sql']
  spec.require_paths = ['lib']

  # The parts of Rails the gem uses. The database driver is the application's: see Adapters::Registry
  spec.add_dependency 'actionpack', '>= 7.1'
  spec.add_dependency 'activerecord', '>= 7.1'
  spec.add_dependency 'railties', '>= 7.1'
  spec.add_dependency 'rubyzip', '>= 2.1.0'
end
