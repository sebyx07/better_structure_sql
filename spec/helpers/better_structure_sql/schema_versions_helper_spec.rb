# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::SchemaVersionsHelper, type: :helper do
  include ActiveSupport::Testing::TimeHelpers

  describe '#format_output_mode' do
    it 'labels the known modes' do
      expect(helper.format_output_mode('multi_file')).to eq('<span class="tag">Multi-file</span>')
      expect(helper.format_output_mode('single_file')).to eq('<span class="tag">Single file</span>')
    end

    it 'renders unknown values as Unknown without echoing them' do
      expect(helper.format_output_mode('<script>')).to eq('<span class="tag">Unknown</span>')
    end
  end

  describe '#format_type_badge' do
    it 'labels the known formats' do
      expect(helper.format_type_badge('sql')).to eq('<span class="tag">SQL</span>')
      expect(helper.format_type_badge('rb')).to eq('<span class="tag">Ruby</span>')
    end

    it 'renders nil and unexpected values as Unknown' do
      expect(helper.format_type_badge(nil)).to eq('<span class="tag">Unknown</span>')
      expect(helper.format_type_badge('"><img src=x>')).to eq('<span class="tag">Unknown</span>')
    end
  end

  describe '#schema_version_timestamp' do
    it 'renders a machine-readable time element' do
      version = build(:schema_version, created_at: Time.utc(2024, 5, 6, 7, 8, 9))
      expect(helper.schema_version_timestamp(version))
        .to eq('<time datetime="2024-05-06T07:08:09Z">2024-05-06 07:08:09 UTC</time>')
    end
  end

  describe '#schema_version_age' do
    it 'renders the relative time with the absolute one as its title' do
      version = build(:schema_version, created_at: Time.utc(2024, 5, 6, 7, 8, 9))
      travel_to Time.utc(2024, 5, 9, 7, 8, 9) do
        expect(helper.schema_version_age(version))
          .to eq('<time datetime="2024-05-06T07:08:09Z" title="2024-05-06 07:08:09 UTC">3 days ago</time>')
      end
    end
  end

  describe '#pagination_item' do
    before { helper.extend(BetterStructureSql::Engine.routes.url_helpers) }

    it 'links to the page when enabled' do
      expect(helper.pagination_item('Older', 2, enabled: true))
        .to match(%r{\A<li><a class="button" href="[^"]*/schema_versions\?page=2">Older</a></li>\z})
    end

    it 'renders a disabled entry without a link' do
      expect(helper.pagination_item('Newer', 0, enabled: false))
        .to eq('<li class="disabled">Newer</li>')
    end
  end
end
