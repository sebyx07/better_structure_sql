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

  it 'groups thousands and writes plurals itself' do
    expect([nil, 0, 999, 1_000, 1_234_567].map { |number| helper.delimited(number) }).to eq(['', '0', '999', '1,000', '1,234,567'])
    expect([0, 1, 1_200].map { |number| helper.counted(number, 'file') }).to eq(['0 files', '1 file', '1,200 files'])
  end

  describe '#schema_version_age' do
    it 'counts whole units of the largest that fits, and has no age for a server whose clock is ahead' do
      now = Time.utc(2024, 5, 9, 7, 8, 9)
      ages = [-1.hour, 59.seconds, 1.minute, 119.minutes, 23.hours, 47.hours, 40.days, 70.days, 3.years].map do |age|
        travel_to(now) { helper.schema_version_age(build(:schema_version, created_at: now - age))[%r{>(.+)</time>}, 1] }
      end
      expect(ages).to eq(['just now', 'just now', '1 minute ago', '1 hour ago', '23 hours ago', '1 day ago', '1 month ago', '2 months ago', '3 years ago'])
    end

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

  describe '#reordered_text_notice' do
    it 'warns of every character that reorders a line, and of no other' do
      reordering = (0x2000..0x20FF).select { |code| helper.reordered_text_notice("a#{[code].pack('U')}b") }
      expect(reordering).to eq([*0x202A..0x202E, *0x2066..0x2069])
    end

    it 'reads what a PostgreSQL database with SQL_ASCII returns: bytes that are not UTF-8' do
      expect(helper.reordered_text_notice("\xFF")).to be_nil
      expect(helper.reordered_text_notice("\xFF\u202E")).to be_present
    end
  end
end
