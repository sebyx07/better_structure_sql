# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'

RSpec.describe 'CI matrix Gemfile' do
  def matrix_dependencies(rails_version)
    script = <<~RUBY
      require 'bundler'
      require 'json'
      definition = Bundler::Dsl.evaluate('gemfiles/matrix.gemfile', nil, {})
      dependencies = definition.dependencies.map do |dependency|
        source = dependency.source
        {
          name: dependency.name,
          requirement: dependency.requirement.to_s,
          uri: source.respond_to?(:uri) ? source.uri : nil,
          branch: source.respond_to?(:options) ? source.options['branch'] : nil
        }
      end
      puts JSON.generate(dependencies)
    RUBY

    output, error, status = Bundler.with_unbundled_env do
      Open3.capture3({ 'RAILS_VERSION' => rails_version, 'DB_ADAPTER' => nil }, RbConfig.ruby, '-e', script)
    end
    expect(status.success?).to be(true), error
    JSON.parse(output)
  end

  it 'uses Rails main without capping JSON for edge' do
    dependencies = matrix_dependencies('edge')
    rails = dependencies.find { |dependency| dependency['name'] == 'rails' }

    expect(rails['uri']).to include('github.com/rails/rails')
    expect(rails['branch']).to eq('main')
    expect(dependencies).not_to include(a_hash_including('name' => 'json'))
  end

  it 'keeps the JSON cap for released Rails versions before 8.1' do
    %w[7.1 7.2 8.0].each do |version|
      dependencies = matrix_dependencies(version)
      expect(dependencies.find { |dependency| dependency['name'] == 'json' }['requirement']).to eq('< 3')
    end
  end

  it 'does not cap JSON for Rails 8.1 or the default bundle' do
    ['8.1', nil].each do |version|
      dependencies = matrix_dependencies(version)
      expect(dependencies).not_to include(a_hash_including('name' => 'json'))
    end
  end
end
