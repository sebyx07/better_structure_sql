# frozen_string_literal: true

require 'rspec/core/rake_task'
require 'rubocop/rake_task'

# No bundler/gem_tasks: its "rake release" would push a tag and the gem, which only CI does (RELEASE.md)
RSpec::Core::RakeTask.new(:spec)
RuboCop::RakeTask.new

task default: %i[spec rubocop]
