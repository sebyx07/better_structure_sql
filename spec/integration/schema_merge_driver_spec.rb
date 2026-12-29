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

  # Without the configuration of whoever runs the specs: a diff.algorithm of their own changes what git merges
  def git(*arguments, environment: {})
    output, status = Open3.capture2e({ 'GIT_CONFIG_GLOBAL' => File::NULL, 'GIT_CONFIG_NOSYSTEM' => '1', **environment },
                                     'git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com', *arguments, chdir: repository)
    [output, status.success?]
  end

  def commit(branch, files)
    git('checkout', '-q', '-B', branch)
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(repository, path)))
      File.write(File.join(repository, path), content)
    end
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

  # Git goes by lines, and can put the column into the table that comes next: branch_merge_spec.rb
  it 'is in conflict when one branch renames a table and the other one adds a column to it' do
    file = lambda do |versions, *tables|
      tables.map { |name, *more| "#{table(name, '"id" bigint', '"code" text', '"total" integer', *more)}\n\n" }.join + structure(versions).lstrip
    end
    products = table('products', '"id" bigint', '"code" text', '"total" integer')
    commit('main', 'structure.sql' => file[[1], 'orders', 'payments', 'products'])
    commit('theirs', 'structure.sql' => file[[1, 3], 'orders', 'products', 'purchases'])
    git('checkout', '-q', 'main')
    commit('ours', 'structure.sql' => file[[1, 2], 'orders', ['payments', '"state" text'], 'products'])

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(false)
    expect(output).to include('CONFLICT (schema): structure.sql: table payments:')
    expect(File.read(File.join(repository, 'structure.sql'))).to include(products, "('1'),\n('2'),\n('3')")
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

  describe 'with three files and no path' do
    let(:files) do
      { 'BASE' => structure('users', [1]), 'OURS' => structure('accounts', 'users', [1, 2]), 'THEIRS' => structure('orders', 'users', [1, 3]) }
    end

    before { files.each { |name, content| File.write(File.join(repository, name), content) } }

    def merge_files
      Open3.capture2e("#{documented_driver[/\A.+merge-driver /]}BASE OURS THEIRS", chdir: repository)
    end

    it 'takes them for versions of a single file, and changes nothing but ours' do
      File.chmod(0o640, File.join(repository, 'OURS'))
      output, status = merge_files

      expect(status).to be_success, output
      expect(File.read(File.join(repository, 'OURS'))).to eq(structure('accounts', 'orders', 'users', [1, 2, 3]))
      expect(File.stat(File.join(repository, 'OURS')).mode & 0o777).to eq(0o640)
      expect(Dir.children(repository)).to match_array(%w[.git .gitattributes structure.sql BASE OURS THEIRS])
    end

    it 'tells git about a conflict also when nobody can read what it is' do
      { 'OURS' => 'text', 'THEIRS' => 'uuid' }.each { |name, type| File.write(File.join(repository, name), files['BASE'].sub('bigint', type)) }
      _output, status = Open3.capture2e("#{documented_driver[/\A.+merge-driver /]}BASE OURS THEIRS 2>&-", chdir: repository)

      expect(status.exitstatus).to eq(100)
    end

    it 'leaves ours alone when the result cannot be written' do
      skip 'root may write everywhere' if Process.uid.zero?

      File.chmod(0o500, repository)
      output, status = merge_files

      expect(output).to include('OURS: Errno::EACCES')
      expect([status.exitstatus, File.read(File.join(repository, 'OURS'))]).to eq([129, files['OURS']])
    ensure
      File.chmod(0o700, repository)
    end
  end

  it 'reads UTF-8 whatever the locale is' do
    commit('main', 'structure.sql' => structure('usérs', [1]))
    commit('theirs', 'structure.sql' => structure('orders', 'usérs', [1, 3]))
    git('checkout', '-q', 'main')
    commit('ours', 'structure.sql' => structure('accounts', 'usérs', [1, 2]))

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs', environment: { 'LC_ALL' => 'C', 'LANG' => 'C' })

    expect(merged).to be(true), output
    expect(File.read(File.join(repository, 'structure.sql'), encoding: 'UTF-8')).to include('"accounts"', '"orders"', '"usérs"')
  end

  # Theirs drops the last table of the first file, ours moves it into the second one with a new table. Git sees two
  # changes that do not touch, and the table is back
  it 'keeps the conflict in the versions of a :chunked directory, which is all that shows a table git brought back' do
    chunks = lambda do |first, second, versions|
      files = { '05_tables/000001.sql' => first, '05_tables/000002.sql' => second }
              .to_h { |path, tables| ["schema/#{path}", "#{tables.map { |name| table(name, '"id" bigint') }.join("\n\n")}\n"] }
      { **files, 'schema/20_migrations/000001.sql' => structure(versions).lstrip }
    end
    commit('main', '.gitattributes' => "schema/** merge=schema\n", **chunks[%w[a c], %w[x y z], [11, 20]])
    commit('theirs', chunks[%w[a], %w[x y z], [11, 20, 30]])
    git('checkout', '-q', 'main')
    commit('ours', chunks[%w[a b], %w[c x y z], [11, 20, 31]])

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(false)
    expect(output).to include('CONFLICT (schema): schema/20_migrations/000001.sql: both sides ran migrations')
    expect(File.read(File.join(repository, 'schema/05_tables/000002.sql'))).to include('"c"')
  end

  # Theirs drops carts and creates the similar coupons, ours adds a column to carts. Git takes that for a renamed
  # file. Without the driver only the versions are in conflict: branch_merge_spec.rb
  it 'names the table when git takes a new one for a renamed one in a :per_object directory, and keeps the conflict in the versions' do
    columns = ['"id" bigint', '"code" text', '"state" text', '"total" integer', '"note" text']
    files = lambda do |versions, tables|
      tables.to_h { |name, lines| ["schema/05_tables/#{name}.sql", "-- Generated by better_structure_sql\n\n#{table(name, *lines)}\n"] }
            .merge('schema/20_migrations/schema_migrations.sql' => structure(versions).lstrip)
    end
    commit('main', '.gitattributes' => "schema/** merge=schema\n", **files[[11, 20], { 'carts' => columns }])
    git('checkout', '-q', '-b', 'theirs')
    git('rm', '-q', 'schema/05_tables/carts.sql')
    commit('theirs', files[[11, 20, 30], { 'coupons' => columns }])
    git('checkout', '-q', 'main')
    commit('ours', files[[11, 20, 31], { 'carts' => [*columns, '"abandoned_at" date'] }])

    output, merged = git('merge', '-q', '-m', 'merge', 'theirs')

    expect(merged).to be(false)
    expect(output).to include('CONFLICT (schema): schema/05_tables/coupons.sql: table carts: the other side changed table carts',
                              'CONFLICT (schema): schema/20_migrations/schema_migrations.sql: both sides ran migrations')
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

  it 'is set up the same way in the usage text and in every guide' do
    root = File.expand_path('../..', __dir__)
    usage, = Open3.capture2(RbConfig.ruby, File.join(root, 'exe/better_structure_sql'), '--help')
    setup = usage.lines.map(&:strip).grep(/merge\.schema\.driver|merge=schema/)

    expect(setup.size).to eq(2)
    %w[docs/guides/large-schemas.md llms.txt].each do |guide|
      expect(File.read(File.join(root, guide)).lines.map(&:strip)).to include(*setup)
    end
  end
end
