# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Status source settings' do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:statuses') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  %w(text/plain text/markdown text/html).each do |content_type|
    it "returns #{content_type} source and reads the status and settings in one SELECT" do
      status = Fabricate(:status, account: user.account, text: '**source** <b>HTML</b>', wxw_content_type: content_type)
      request_headers = headers
      queries = []
      subscriber = lambda do |_name, _started, _finished, _id, payload|
        sql = payload[:sql]
        queries << sql if sql.start_with?('SELECT') && sql.match?(/\b(?:FROM|JOIN) "(?:statuses|wxw_status_settings)"/)
      end

      Status.uncached do
        ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
          get "/api/v1/statuses/#{status.id}/source", headers: request_headers
        end
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('text' => status.text, 'content_type' => content_type)
      expect(queries.size).to eq 1
      expect(queries.first).to include('LEFT OUTER JOIN "wxw_status_settings"')
    end
  end

  context 'with an incoming Markdown Note' do
    let(:sender) { Fabricate(:account, domain: 'remote.example', uri: 'https://remote.example/users/author') }
    let(:uri) { "#{sender.uri}/notes/markdown" }
    let(:html) { '<p>Rendered by the sender</p>' }
    let(:updated) { Time.current.utc.change(usec: 0) }

    def receive_note(type, attributes)
      note = { 'id' => uri, 'type' => 'Note', 'attributedTo' => sender.uri, 'to' => ['https://www.w3.org/ns/activitystreams#Public'],
               'published' => 1.hour.ago.iso8601, 'content' => html }.merge(attributes)
      activity = { 'id' => "#{uri}##{type}", 'type' => type, 'actor' => sender.uri, 'object' => note }
      "ActivityPub::Activity::#{type}".constantize.new(activity, sender, delivered_to_account_id: user.account_id).perform
      Status.find_by!(uri: uri)
    end

    it 'stores the typed source verbatim, renders it locally, and retains each revision when reverting to HTML' do
      first = "  **First**  \r\n"
      status = receive_note('Create', 'source' => { 'mediaType' => 'Text/Markdown; charset=utf-8', 'content' => first }, '_misskey_content' => 'Compatibility text')
      expect(status).to have_attributes(text: first, wxw_content_type: 'text/markdown')
      get "/api/v1/statuses/#{status.id}", headers: headers
      expect(response.parsed_body.fetch('content')).to include('<strong>First</strong>')

      second = "## Second\n\n  :cat: & text\n"
      status = receive_note('Update', 'source' => { 'mediaType' => 'text/markdown', 'content' => second }, 'updated' => updated.iso8601)
      expect(status).to have_attributes(text: second, wxw_content_type: 'text/markdown')
      status = receive_note('Update', 'source' => { 'mediaType' => 'text/html', 'content' => '<p>Another version</p>' }, 'updated' => (updated + 1.second).iso8601)
      expect(status).to have_attributes(text: html, wxw_content_type: 'text/html', wxw_status_setting: nil)
      expect(status.edits.ordered.map { |edit| [edit.text, edit.wxw_content_type] }).to eq [[first, 'text/markdown'], [second, 'text/markdown'], [html, 'text/html']]
    end

    it 'uses the originating domain for unqualified mentions without rewriting the source' do
      local = Fabricate(:account, username: 'reader')
      remote = Fabricate(:account, username: 'reader', domain: sender.domain, url: 'https://remote.example/@reader')
      tags = [local, remote].map { |account| { 'type' => 'Mention', 'name' => "@#{account.acct}", 'href' => ActivityPub::TagManager.instance.uri_for(account) } }
      status = receive_note('Create', 'source' => { 'mediaType' => 'text/markdown', 'content' => '**@reader**' }, 'tag' => tags)
      expect(status.text).to eq '**@reader**'
      expect(status.active_mentions.pluck(:account_id)).to contain_exactly(local.id, remote.id)
      get "/api/v1/statuses/#{status.id}", headers: headers
      expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('content')).css('strong a').map { |link| link['href'] }).to eq [remote.url]
    end

    it 'uses the received HTML when the Markdown source is empty or malformed' do
      [nil, '  ', { 'en' => 'invalid' }].each do |source|
        parser = ActivityPub::Parser::StatusParser.new({ 'type' => 'Note', 'content' => html, 'source' => { 'mediaType' => 'text/markdown', 'content' => source } })
        expect(parser.wxw_content_type).to be_nil
        expect(parser.processed_text).to eq html
      end
    end
  end
end
