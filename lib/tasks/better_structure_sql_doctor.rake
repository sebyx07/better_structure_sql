# frozen_string_literal: true

# Loading the file again would add every action a second time
return if Rake::Task.tasks.any? { |task| task.actions.any? { |action| action.source_location&.first == __FILE__ } }

require 'better_structure_sql/tasks'

titles = { error: 'Errors', warning: 'Warnings', info: 'Left out on purpose' }

print_findings = lambda do |findings|
  next puts('No problems found') if findings.empty?

  findings.group_by(&:severity).each do |severity, group|
    puts "#{titles.fetch(severity)} (#{group.size})"
    group.group_by(&:fix).each { |fix, same| puts same.map { |finding| "  * #{finding.message}" }, "    To do: #{fix}" }
    puts
  end
end

check = lambda do |config = BetterStructureSql.configuration, connection = BetterStructureSql.connection|
  findings = BetterStructureSql::Doctor.new(config, connection).findings
  print_findings.call(findings)

  failing = ENV['STRICT'] == '1' ? %i[error warning] : %i[error]
  exit 1 if findings.any? { |finding| failing.include?(finding.severity) }
end

# As in every task of the gem: the reason on stderr instead of a backtrace
abort_on_error = lambda do |&work|
  work.call
rescue BetterStructureSql::Error => e
  abort "Error checking the schema: #{e.message}"
end

namespace :db do
  namespace :schema do
    desc 'Report what a schema dump would leave out, and settings that do not work (STRICT=1 fails on warnings too)'
    task doctor: :environment do
      abort_on_error.call { check.call }
    end

    # As db:schema:dump_better:<name>: one task per database, only when there are several
    BetterStructureSql::Tasks.database_names.each do |name|
      namespace :doctor do
        desc "Report what a schema dump of the #{name} database would leave out"
        task name => :load_config do
          abort_on_error.call do
            BetterStructureSql::Tasks.with_database(name) { |config, connection| check.call(config, connection) }
          end
        end
      end
    end
  end
end
