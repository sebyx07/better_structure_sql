# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::EventGenerator do
  include_context 'with a generator'

  it 'writes the complete statements of the adapter as they are' do
    definition = <<~SQL.chomp
      SET @saved_time_zone = @@time_zone, time_zone = 'SYSTEM';
      CREATE EVENT `purge` ON SCHEDULE EVERY 1 DAY ON COMPLETION NOT PRESERVE ENABLE DO DELETE FROM sessions;
      SET time_zone = @saved_time_zone;
    SQL

    expect(generator.generate({ name: 'purge', definition: })).to eq(definition)
  end
end
