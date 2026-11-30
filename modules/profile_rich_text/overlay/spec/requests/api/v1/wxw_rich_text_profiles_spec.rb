# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Rich text profiles', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'read:accounts write:accounts'

  let(:account) { user.account }

  it 'advertises only the formats enabled for profiles' do
    get '/api/v1/profile', headers: headers
    if defined?(Wxw::MfmProfile)
      expect(response.parsed_body.fetch('wxw_bio_formats')).to eq(%w(plain mfm markdown html))
    else
      expect(response.parsed_body.fetch('wxw_bio_formats')).to eq(%w(plain markdown html))
      patch '/api/v1/profile', params: { wxw_bio_format: 'mfm', note: '$[spin Hello]' }, headers: headers, as: :json
      expect(response).to have_http_status(422)
    end
  end

  it 'round-trips Markdown in the editor, credential and public APIs' do
    target = 'https://example.org/about?q=one&lang=en#bio'
    source = "**hello** [About me](#{target})"
    patch '/api/v1/profile', params: { note: source, wxw_bio_format: 'markdown' }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body).to include('wxw_bio_format' => 'markdown', 'note' => source, 'formatted_note' => include('<strong>hello</strong>'))

    patch '/api/v1/accounts/update_credentials', params: { display_name: 'Alice' }, headers: headers
    expect(response.parsed_body.fetch('source')).to include('note' => source, 'wxw_bio_format' => 'markdown')
    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body.fetch('note')).to include('<strong>hello</strong>')
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('note')).at_css('a')['href']).to eq(target)
    get "/ap/users/#{account.id}", headers: { 'ACCEPT' => 'application/activity+json' }
    expect(response.parsed_body.fetch('summary')).to include('<strong>hello</strong>')
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('summary')).at_css('a')['href']).to eq(target)
    expect(response.parsed_body).not_to have_key('_misskey_summary')
  end

  it 'sanitizes HTML, keeps other settings and switches back to plain text' do
    Wxw::AccountSetting.write_key(account.id, 'other', true)
    source = '<b title="greeting">hello</b><script>unsafe()</script>'
    patch '/api/v1/accounts/update_credentials', params: { note: source, wxw_bio_format: 'html' }, headers: headers
    expect(response.parsed_body.dig('source', 'note')).to eq(source)
    expect(Nokogiri::HTML5.fragment(response.parsed_body.fetch('note')).at_css('b').text).to eq('hello')
    expect(response.parsed_body.fetch('note')).not_to include('<script')

    patch '/api/v1/profile', params: { wxw_bio_format: 'plain' }, headers: headers, as: :json
    expect(response.parsed_body.fetch('formatted_note')).to include('&lt;b')
    expect(Wxw::AccountSetting.find(account.id).settings).to eq('other' => true)
  end

  it 'defaults to plain text and keeps both source and format when a write fails' do
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body.fetch('wxw_bio_format')).to eq('plain')
    patch '/api/v1/profile', params: { note: 'keep me', wxw_bio_format: 'markdown' }, headers: headers, as: :json
    patch '/api/v1/profile', params: { note: 'bad', wxw_bio_format: 'unsupported' }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    patch '/api/v1/profile', params: { note: 'a' * (Account::NOTE_LENGTH_LIMIT + 1), wxw_bio_format: 'html' }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body).to include('wxw_bio_format' => 'markdown', 'note' => 'keep me')
  end
end
