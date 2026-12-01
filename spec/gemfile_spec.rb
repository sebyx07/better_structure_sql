# frozen_string_literal: true

require 'bundler'

RSpec.describe 'Matrix Gemfile' do
  def dependencies_for(rails_version)
    previous_version = ENV.fetch('RAILS_VERSION', nil)
    ENV['RAILS_VERSION'] = rails_version
    dsl = Bundler::Dsl.new
    dsl.eval_gemfile(File.expand_path('../gemfiles/matrix.gemfile', __dir__))
    dsl.dependencies
  ensure
    ENV['RAILS_VERSION'] = previous_version
  end

  it 'uses Rails main without a JSON cap for edge' do
    dependencies = dependencies_for('edge')
    rails = dependencies.find { |dependency| dependency.name == 'rails' }

    expect(rails.source.uri).to eq('https://github.com/rails/rails.git')
    expect(rails.source.options['branch']).to eq('main')
    expect(dependencies.map(&:name)).not_to include('json')
  end

  it 'caps JSON for Rails before 8.1' do
    dependencies = dependencies_for('7.2')
    json = dependencies.find { |dependency| dependency.name == 'json' }

    expect(json.requirement.to_s).to eq('< 3')
  end

  it 'does not cap JSON for Rails 8.1' do
    expect(dependencies_for('8.1').map(&:name)).not_to include('json')
  end

  it 'does not add a JSON cap when the Rails version is unset' do
    expect(dependencies_for(nil).map(&:name)).not_to include('json')
  end
end
