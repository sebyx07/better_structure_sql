# frozen_string_literal: true

require 'rails_helper'

# What the pages contain. Access control, downloads and headers: engine_spec.rb.
RSpec.describe 'BetterStructureSql pages', type: :request do
  # The Accept header of a browser: templates that are not HTML (the stylesheet, the
  # viewer script) are found by any request that accepts */*, but not by a browser's
  # unless they are rendered with their own format
  let(:browser) { { 'Accept' => 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' } }

  before(:all) do
    Rails.application.routes.draw do
      mount BetterStructureSql::Engine, at: '/admin/schema', as: 'schema_ui'
    end
  end

  after { BetterStructureSql.reset_configuration }

  def page
    response.parsed_body
  end

  def visit(path)
    get "/admin/schema/schema_versions#{path}", headers: browser
    expect(response).to have_http_status(:success)
  end

  def texts(selector)
    page.css(selector).map { |node| node.text.squish }
  end

  describe 'every page' do
    let!(:version) { create(:schema_version) }

    ['', '/%<id>d'].each do |path|
      context "with #{path.presence || 'the list'}" do
        before { visit(format(path, id: version.id)) }

        it 'loads nothing: no request leaves the page' do
          expect(page.css('link, img, iframe, [src], [srcset]')).to be_empty
          expect(response.body).not_to match(%r{https?://|url\(|@import})
        end

        it 'carries its style and script inline, with the nonce of the policy' do
          nonces = page.css('style, script').pluck('nonce').uniq
          expect(page.css('style').text).to include('prefers-color-scheme: dark')
          expect(nonces.size).to eq(1)
          expect(response.headers['Content-Security-Policy']).to include("style-src 'self' 'nonce-#{nonces.first}'")
        end

        it 'has no style attributes or inline handlers, which a policy with a nonce blocks' do
          names = page.xpath('//@*').map(&:name)
          expect(names.grep(/\A(?:style|on\w+)\z/)).to be_empty
        end

        it 'does not send the notes on the stylesheet and the script' do
          expect(response.body).not_to include('The whole stylesheet of the engine', 'Turns the plain <pre>')
        end

        it 'has one heading, a title and a skip link to the main content' do
          expect(page.css('h1').size).to eq(1)
          expect(page.at_css('title').text).to end_with(' - BetterStructureSql')
          expect(page.at_css(page.at_css('body a')['href']).name).to eq('main')
        end
      end
    end
  end

  describe 'the list' do
    it 'describes each version' do
      create(:schema_version, :multi_file, pg_version: '17.2', created_at: Time.utc(2024, 5, 6, 7, 8, 9), content: 'a' * 2048)
      visit('')

      expect(texts('tbody th')).to eq(["##{BetterStructureSql::SchemaVersion.last.id}"])
      expect(texts('tbody td')).to match(
        [
          /\A2024-05-06 07:08:09 UTC \(.+ ago\)\z/, '17.2', 'SQL', 'Multi-file', '5 files', '2.0 KB',
          BetterStructureSql::SchemaVersion.last.content_hash.first(8), /\ADownload version \d+\z/
        ]
      )
      expect(page.css('tbody time').last['title']).to eq('2024-05-06 07:08:09 UTC')
    end

    it 'compares two versions, by default the newest with the one before it' do
      oldest, previous, newest = Array.new(3) { |i| create(:schema_version, created_at: Time.utc(2024, 1, 1 + i)) }
      visit('')

      form = page.at_css('form')
      expect([form['action'], form['method']]).to eq(['/admin/schema/schema_versions/compare', 'get'])
      expect(form.css('[name=from]').pluck('value')).to eq([newest, previous, oldest].map { |version| version.id.to_s })
      expect(form.at_css('[name=from][checked]')['value']).to eq(previous.id.to_s)
      expect(form.at_css('[name=to][checked]')['value']).to eq(newest.id.to_s)
      expect(form.css('input').pluck('aria-label')).to all(be_present)
    end

    it 'compares without a script, also in a host whose forms Rails UJS sends' do
      default = ActionView::Helpers::FormHelper.form_with_generates_remote_forms
      ActionView::Helpers::FormHelper.form_with_generates_remote_forms = true
      2.times { create(:schema_version) }
      visit('')
      expect(page.at_css('form').key?('data-remote')).to be(false)
    ensure
      ActionView::Helpers::FormHelper.form_with_generates_remote_forms = default
    end

    it 'has nothing to compare a single version with' do
      create(:schema_version)
      visit('')
      expect(page.css('input, button')).to be_empty
    end

    context 'without versions' do
      it 'says how to store the first one' do
        BetterStructureSql.configuration.enable_schema_versions = true
        visit('')
        expect(texts('.empty pre')).to eq(['rails db:schema:store'])
      end

      it 'says how to turn versions on when they are off' do
        BetterStructureSql.configuration.enable_schema_versions = false
        visit('')
        expect(texts('.empty pre')).to eq(['config.enable_schema_versions = true', 'rails db:schema:store'])
      end
    end
  end

  describe 'a version' do
    let(:content) do
      <<~SQL
        \n\nCREATE TABLE "</code></pre><script>alert(1)</script>" (id bigint);
        COMMENT ON TABLE t IS '<img src=x onerror=alert(1)> &amp;';
      SQL
    end

    it 'shows the schema as text, unchanged and without JavaScript' do
      visit("/#{create(:schema_version, content:).id}")
      expect(page.at_css('pre#schema-content').text).to eq(content)
      expect(page.css('pre#schema-content *').map(&:name)).to eq(['code'])
      expect(page.css('script').size).to eq(1)
    end

    it 'hides what only works with JavaScript until the script shows it' do
      visit("/#{create(:schema_version).id}")
      expect(page.css('.outline, [data-tools]')).to all(satisfy { |node| node.key?('hidden') })
      expect(page.css('button').map { |button| button.ancestors('[data-tools]').size }).to all(eq(1))
    end

    it 'links to the download, the raw text and the changes it brought' do
      id = create(:schema_version).id
      visit("/#{id}")
      expect(page.css('main .toolbar a').pluck('href')).to eq(
        ["/admin/schema/schema_versions/#{id}/download", "/admin/schema/schema_versions/#{id}/raw", "/admin/schema/schema_versions/compare?to=#{id}"]
      )
    end

    it 'offers the history of objects for SQL, the only format that can be compared' do
      visit("/#{create(:schema_version).id}")
      expect(page.at_css('[data-schema]')['data-history-url']).to eq('/admin/schema/schema_versions/history')
      visit("/#{create(:schema_version, format_type: 'rb').id}")
      expect(page.at_css('[data-schema]').key?('data-history-url')).to be(false)
    end

    it 'sends no viewer for a schema that is too large to display' do
      visit("/#{create(:schema_version, content: 'x' * 1_100_000).id}")
      expect(texts('.notice')).to eq(['This schema is too large to display in the browser (1.05 MB, the limit is 1 MB). Download it to read it in your editor.'])
      expect(page.css('pre, script')).to be_empty
    end
  end
end
