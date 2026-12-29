# frozen_string_literal: true

require 'spec_helper'
require 'active_support/core_ext/erb/util'
require 'better_structure_sql/adapters/query_log_tags'

RSpec.describe BetterStructureSql::Adapters::QueryLogTags do
  let(:logs) { ActiveRecord::QueryLogs }
  let(:rails_values) do
    {
      application: 'Blog', pid: '4242', socket: '/tmp/my sql.sock', db_host: '127.0.0.1', database: '/home/jane doe/blog, new/dev.sqlite3',
      source_location: "db/migrate/1_a.rb:3:in 'CreateA#change'", controller: 'posts', action: 'create', namespaced_controller: 'admin/posts', job: 'Admin::ImportJob'
    }
  end

  # Rails edge asks the configuration of the database first, which has no settings of its own here
  let(:connection) do
    db_config = double('db_config', query_log_tags_config: nil, query_log_tags_format: nil, query_log_tags_prepend_comment: nil)
    double('connection', pool: double('pool', db_config:))
  end

  # What Rails itself makes of the statement
  def tagged(sql, format: :legacy, **values)
    logs.tags = [values]
    logs.respond_to?(:update_formatter) ? logs.update_formatter(format) : logs.tags_formatter = format
    logs.call(sql, connection)
  end

  def strip(sql) = described_class.strip(sql, dialect: :sqlite)

  around do |example|
    before = [logs.tags, logs.taggings]
    example.run
  ensure
    logs.tags, logs.taggings = before
    logs.respond_to?(:update_formatter) ? logs.update_formatter(:legacy) : logs.tags_formatter = :legacy
  end

  %i[legacy sqlcommenter].each do |format|
    describe "with the #{format} format" do
      it 'removes every tag of Rails, alone and with others, also when the option is off now' do
        texts = [*rails_values.map { |name, value| { name => value } }, rails_values].map { |values| tagged('SELECT 1', format:, **values) }
        logs.tags = [:application]

        expect(texts).to all(start_with('SELECT 1 /*').and(end_with('*/')))
        expect(texts.map { |sql| strip(sql) }.uniq).to eq(['SELECT 1'])
      end

      it 'removes a tag the application has configured, whatever its value is' do
        values = { application: 'my blog', owner: "team */ /* it's, 50% ; café" }
        text = tagged('SELECT 1', format:, **values)

        expect(strip(text)).to eq('SELECT 1')
        logs.tags = [:application]
        expect(strip(text)).to eq(text)
        logs.taggings = { owner: -> { 'billing' } }
        expect(strip(tagged('SELECT 1', format:, owner: 'billing'))).to eq('SELECT 1')
      end

      it 'removes nothing but what Rails added' do
        sql = ["SELECT 1\n", 'SELECT 1 /* mine */', "SELECT 1 -- it's mine", 'SELECT 1 /*application:Blog*/']

        expect(sql.map { |text| strip(tagged(text, format:, application: 'Blog')) }).to eq(sql)
      end
    end
  end

  it 'finds the tags in the configuration of the application while the option is off' do
    config = double('config', active_record: double(query_log_tags: [:owner, { application: 'my blog' }]))
    stub_const('Rails', double(application: double(config:)))

    expect(strip('SELECT 1 /*application:my blog,owner:billing*/')).to eq('SELECT 1')
  end

  it 'keeps what the author of a statement may have written' do
    comments = [
      '/* covers the report */', '/*owner:billing*/', '/*application:Blog,owner:billing*/', "/*application='Blog',owner='billing'*/",
      '/* application:Blog */', '/*application: Blog*/', '/*application:the blog*/', '/*action:drop it later*/', '/*pid:unknown*/',
      "/*application='the blog'*/", "/*application='Blog',action:show*/", '/*application:Blog', '/**/', '/*application:*/'
    ]

    comments.each { |comment| expect(strip("SELECT 1 #{comment}")).to eq("SELECT 1 #{comment}") }
  end

  it 'keeps a tag that is not the last thing of the text, or not a comment of its own' do
    texts = [
      'SELECT 1 /*application:Blog*/ + 1', 'SELECT 1 /*application:Blog*/;', "SELECT ' /*application:Blog*/'", 'SELECT 1/*application:Blog*/',
      "SELECT 1\n/*application:Blog*/", 'SELECT 1 /* see /*application:Blog*/', ' /*application:Blog', '/*application:Blog*/', '*/', ''
    ]

    expect(texts.map { |sql| strip(sql) }).to eq(texts)
  end

  it 'reads a MySQL text by its dialect and its sql_mode' do
    texts = ["RETURN 'it\\'s' # /* mine", "RETURN 'C:\\'"].map { |sql| tagged(sql, application: 'Blog') }

    expect(described_class.strip(texts.first, dialect: :mysql)).to eq("RETURN 'it\\'s' # /* mine")
    expect(described_class.strip(texts.last, dialect: :mysql, sql_mode: 'NO_BACKSLASH_ESCAPES')).to eq("RETURN 'C:\\'")
  end
end
