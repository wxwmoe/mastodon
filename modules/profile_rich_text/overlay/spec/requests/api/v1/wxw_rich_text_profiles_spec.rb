# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Rich text profiles', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'read:accounts write:accounts'

  let(:account) { user.account }

  it "advertises the editor's biography formats only in /api/v2/instance" do
    get '/api/v1/profile', headers: headers
    formats = response.parsed_body.fetch('wxw_note_mime_types')

    get '/api/v2/instance'
    capabilities = response.parsed_body.fetch('configuration').fetch('accounts')
    expect(capabilities.fetch('wxw_note_mime_types')).to eq(formats)
    expect(capabilities).not_to have_key('wxw_bio_formats')
    ordered = %w(wxw_is_cat wxw_emoji_packs wxw_note_mime_types).select { |key| capabilities.key?(key) }
    expect(capabilities.keys.last(ordered.size)).to eq(ordered)

    get '/api/v1/instance'
    expect(response.parsed_body.fetch('configuration').fetch('accounts')).not_to have_key('wxw_note_mime_types')
  end

  it 'advertises only the formats enabled for profiles' do
    get '/api/v1/profile', headers: headers
    if defined?(Wxw::MfmProfile)
      expect(response.parsed_body.fetch('wxw_note_mime_types')).to eq(%w(text/plain text/x.misskeymarkdown text/markdown text/html))
    else
      expect(response.parsed_body.fetch('wxw_note_mime_types')).to eq(%w(text/plain text/markdown text/html))
      Wxw::AccountSetting.write_key(account.id, 'bio', { 'format' => 'mfm' })
      get '/api/v1/profile', headers: headers
      expect(response.parsed_body.fetch('content_type')).to eq('text/plain')
      patch '/api/v1/profile', params: { content_type: 'text/x.misskeymarkdown', note: '$[spin Hello]' }, headers: headers, as: :json
      expect(response).to have_http_status(422)
      expect(account.reload.wxw_note_settings).to eq('format' => 'mfm')
    end
  end

  it 'reads the MIME of a previously saved bio and retains it across a formatless edit' do
    Wxw::AccountSetting.write_key(account.id, 'bio', { 'format' => 'markdown' })
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body.fetch('content_type')).to eq('text/markdown')
    patch '/api/v1/accounts/update_credentials', params: { note: '**still Markdown**' }, headers: headers, as: :json
    expect(response.parsed_body.fetch('source')).to include('content_type' => 'text/markdown', 'note' => '**still Markdown**')
    expect(response.parsed_body.fetch('note')).to include('<strong>still Markdown</strong>')
    get '/api/v1/accounts/verify_credentials', headers: headers
    expect(response.parsed_body.fetch('source')).to include('content_type' => 'text/markdown', 'note' => '**still Markdown**')
    expect(account.reload.wxw_note_settings).to eq('format' => 'markdown')
  end

  it 'rejects format shortcuts and malformed MIME values on either write endpoint' do
    ['/api/v1/profile', '/api/v1/accounts/update_credentials'].each do |path|
      ['markdown', nil, ['text/markdown']].each do |type|
        patch path, params: { note: 'Invalid edit', content_type: type }, headers: headers, as: :json
        expect(response).to have_http_status(422)
      end
    end
    expect(account.reload.note).not_to eq('Invalid edit')
  end

  it 'round-trips Markdown in the editor, credential and public APIs' do
    target = 'https://example.org/about?q=one&lang=en#bio'
    source = "**hello** [About me](#{target})"
    patch '/api/v1/profile', params: { note: source, content_type: 'text/markdown' }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body).to include('content_type' => 'text/markdown', 'note' => source, 'formatted_note' => include('<strong>hello</strong>'))

    patch '/api/v1/accounts/update_credentials', params: { display_name: 'Alice' }, headers: headers
    expect(response.parsed_body.fetch('source')).to include('note' => source, 'content_type' => 'text/markdown')
    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body.fetch('note')).to include('<strong>hello</strong>')
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('note')).at_css('a')['href']).to eq(target)
    get "/ap/users/#{account.id}", headers: { 'ACCEPT' => 'application/activity+json' }
    expect(response.parsed_body.fetch('summary')).to include('<strong>hello</strong>')
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('summary')).at_css('a')['href']).to eq(target)
    expect(response.parsed_body).not_to have_key('_misskey_summary')
  end

  it 'adds an MFM equivalent for Markdown headings and lists in the actor and profile updates' do
    source = "## About\n\n1. Cats\n2. Code"
    patch '/api/v1/profile', params: { note: source, content_type: 'text/markdown' }, headers: headers, as: :json
    expect(response.parsed_body.fetch('note')).to eq(source)

    get "/ap/users/#{account.id}", headers: { 'ACCEPT' => 'application/activity+json' }
    actor = response.parsed_body
    html = Nokogiri::HTML5.fragment(actor.fetch('summary'))
    expect(html.at_css('h2').text).to eq('About')
    expect(html.css('li').map(&:text)).to eq(%w(Cats Code))
    expect(actor.fetch('_misskey_summary')).to include('$[x2 <b><plain>About</plain></b>]', '1. <plain>Cats</plain>', '2. <plain>Code</plain>')
    expect(actor.fetch('@context').grep(Hash).last).to include('_misskey_summary' => 'https://misskey-hub.net/ns#_misskey_summary')

    update = serialized_record_json(account.reload, ActivityPub::UpdateActorSerializer, adapter: ActivityPub::Adapter)
    expect(update.fetch('object')).to include(actor.slice('summary', '_misskey_summary'))
  end

  %w(text/plain text/html).each do |format|
    it "federates a #{format} bio using the standard summary" do
      patch '/api/v1/profile', params: { note: '<h2>About</h2>', content_type: format }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      get "/ap/users/#{account.id}", headers: { 'ACCEPT' => 'application/activity+json' }
      expect(response.parsed_body.fetch('summary')).to include('About')
      expect(response.parsed_body).to_not have_key('_misskey_summary')
    end
  end

  it 'sanitizes HTML, keeps other settings and switches back to plain text' do
    Wxw::AccountSetting.write_key(account.id, 'other', true)
    source = '<b title="greeting">hello</b><script>unsafe()</script>'
    patch '/api/v1/accounts/update_credentials', params: { note: source, content_type: 'text/html' }, headers: headers
    expect(response.parsed_body.dig('source', 'note')).to eq(source)
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('note')).at_css('b').text).to eq('hello')
    expect(response.parsed_body.fetch('note')).not_to include('<script')

    patch '/api/v1/profile', params: { content_type: 'text/plain' }, headers: headers, as: :json
    expect(response.parsed_body.fetch('formatted_note')).to include('&lt;b')
    expect(Wxw::AccountSetting.find(account.id).settings).to eq('other' => true)
  end

  it 'defaults to plain text and keeps both source and format when a write fails' do
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body.fetch('content_type')).to eq('text/plain')
    patch '/api/v1/profile', params: { note: 'keep me', content_type: 'text/markdown' }, headers: headers, as: :json
    patch '/api/v1/profile', params: { note: 'bad', content_type: 'unsupported' }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    patch '/api/v1/profile', params: { note: 'a' * (Account::NOTE_LENGTH_LIMIT + 1), content_type: 'text/html' }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body).to include('content_type' => 'text/markdown', 'note' => 'keep me')
  end
end
