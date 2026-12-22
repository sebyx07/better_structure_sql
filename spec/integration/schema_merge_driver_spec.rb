# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'

# The whole path a user takes: attributes, driver configuration, two branches, git merge
RSpec.describe 'better_structure_sql merge-driver' do
  def table(name, *lines)
    "CREATE TABLE IF NOT EXISTS \"#{name}\" (\n#{lines.map { |line| "  #{line}" }.join(",\n")}\n);"
  end

  let(:repository) { Dir.mktmpdir }

  after { FileUtils.rm_rf(repository) }

  # The line the usage text tells people to run, with this checkout in place of the installed gem
  def documented_driver
    executable = File.expand_path('../../exe/better_structure_sql', __dir__)
    usage, = Open3.capture2(RbConfig.ruby, executable, '--help')
    usage[/merge\.schema\.driver '(.+)'/, 1].sub('bundle exec better_structure_sql', "#{RbConfig.ruby} -W0 -I#{File.expand_path('../../lib', __dir__)} #{executable}")
  end

  def git(*arguments)
    output, status = Open3.capture2e('git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com', *arguments, chdir: repository)
    [output, status.success?]
  end

  def commit(branch, files)
    git('checkout', '-q', '-B', branch)
    files.each { |path, content| File.write(File.join(repository, path), content) }
    git('add', '.')
    git('commit', '-qm', branch)
  end

  def structure(*tables, versions)
    "#{tables.map { |name| table(name, '"id" bigint') }.join("\n\n")}\n\n-- Schema Migrations\n" \
      "INSERT INTO \"schema_migrations\" (version) VALUES\n#{versions.map { |version| "('#{version}')" }.join(",\n")}\nON CONFLICT DO NOTHING;\n"
  end

  before do
    git('init', '-q')
    git('config', 'merge.schema.driver', documented_driver)
    commit('main', '.gitattributes' => "structure.sql merge=schema\n", 'structure.sql' => structure('users', [1]))
  end

  it 'merges two branches that both added a table and a migration' do
    commit('theirs', 'structure.sql' => structure('orders', 'users', [1, 3]))
    git('checkout', '-q', 'main')
    commit('ours', 'structure.sql' => structure('accounts', 'users', [1, 2]))

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(true), output
    expect(File.read(File.join(repository, 'structure.sql'))).to eq(structure('accounts', 'orders', 'users', [1, 2, 3]))
  end

  it 'stops the merge on a real conflict and names the object' do
    commit('theirs', 'structure.sql' => structure('users', [1]).sub('"id" bigint', '"id" uuid'))
    git('checkout', '-q', 'main')
    commit('ours', 'structure.sql' => structure('users', [1]).sub('"id" bigint', '"id" text'))

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(false)
    expect(output).to include('CONFLICT (schema): structure.sql: table users: the other side changed users.id')
    expect(File.read(File.join(repository, 'structure.sql'))).to include('<<<<<<< ours', '"id" text', '=======', '"id" uuid', '>>>>>>> theirs')
  end

  # git takes a plain failure for a conflict and leaves ours in the file, without a marker that says so
  {
    'fails' => [->(driver) { driver.sub('%B', 'missing-file') }, 'better_structure_sql merge-driver: structure.sql: Errno::ENOENT'],
    # As Bundler does when a gem of the other branch is not installed, and rbenv when the Ruby is not
    'cannot be run and the shell gets the exit status 1' => [->(driver) { driver.sub(RbConfig.ruby, 'false') }, 'failed to execute internal merge'],
    'is not there' => [->(driver) { driver.sub(RbConfig.ruby, 'no-such-command') }, 'no-such-command']
  }.each do |what, (change, message)|
    it "stops the merge and leaves the file alone when the driver itself #{what}" do
      commit('theirs', 'structure.sql' => structure('orders', 'users', [1, 3]))
      git('checkout', '-q', 'main')
      ours = structure('accounts', 'users', [1, 2])
      commit('ours', 'structure.sql' => ours)
      git('config', 'merge.schema.driver', change.call(documented_driver))

      output, merged = git('merge', '-m', 'merge', 'theirs')

      expect(merged).to be(false)
      expect(output).to include(message)
      expect(git('status', '--porcelain').first).to eq('')
      expect(File.read(File.join(repository, 'structure.sql'))).to eq(ours)
    end
  end

  it 'takes the three files alone, whatever their names are, and leaves ours alone when the result cannot be written' do
    files = { 'BASE' => structure('users', [1]), 'OURS' => structure('accounts', 'users', [1, 2]), 'THEIRS' => structure('orders', 'users', [1, 3]) }
    files.each { |name, content| File.write(File.join(repository, name), content) }
    command = "#{documented_driver[/\A.+merge-driver /]}BASE OURS THEIRS"
    Dir.mkdir(File.join(repository, 'OURS.merged'))

    output, status = Open3.capture2e(command, chdir: repository)
    expect(output).to include('OURS: Errno::EISDIR')
    expect([status.exitstatus, File.read(File.join(repository, 'OURS'))]).to eq([129, files['OURS']])

    Dir.rmdir(File.join(repository, 'OURS.merged'))
    output, status = Open3.capture2e(command, chdir: repository)
    expect(status).to be_success, output
    expect(File.read(File.join(repository, 'OURS'))).to eq(structure('accounts', 'orders', 'users', [1, 2, 3]))
    expect(Dir.children(repository)).not_to include('OURS.merged')
  end

  it 'reads UTF-8 whatever the locale is' do
    commit('main', 'structure.sql' => structure('usérs', [1]))
    commit('theirs', 'structure.sql' => structure('orders', 'usérs', [1, 3]))
    git('checkout', '-q', 'main')
    commit('ours', 'structure.sql' => structure('accounts', 'usérs', [1, 2]))

    output, status = Open3.capture2e({ 'LC_ALL' => 'C', 'LANG' => 'C' }, 'git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com',
                                     'merge', '-q', '-m', 'merge', 'theirs', chdir: repository)

    expect(status).to be_success, output
    expect(File.read(File.join(repository, 'structure.sql'), encoding: 'UTF-8')).to include('"accounts"', '"orders"', '"usérs"')
  end

  it 'keeps both versions of a file that is not a dump, as a conflict' do
    commit('main', '.gitattributes' => "* merge=schema\n", 'README.md' => "# Schema\n\nGenerated.\n")
    commit('theirs', 'README.md' => "# Schema\n\nGenerated, do not edit.\n")
    git('checkout', '-q', 'main')
    commit('ours', 'README.md' => "# Schema\n\nWritten by a tool.\n")

    _output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(false)
    expect(File.read(File.join(repository, 'README.md')))
      .to eq("# Schema\n\n<<<<<<< ours\nWritten by a tool.\n=======\nGenerated, do not edit.\n>>>>>>> theirs\n")
  end
end
