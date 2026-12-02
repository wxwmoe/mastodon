# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Misskey profiles', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'read:accounts write:accounts'

  let(:source) { '$[spin **Hello**] $[ruby **東京** とう きょう] :wave::wave:' }
  let(:name) { ':cat::cat: :missing:' }
  let(:uri) { 'https://peer.example/users/alice' }

  it 'keeps the editor source and federates an Actor and Update readable by both platforms' do
    %w(cat wave).each { |code| Fabricate(:custom_emoji, shortcode: code) }
    patch '/api/v1/profile', params: { note: source, display_name: name, content_type: 'text/x.misskeymarkdown' }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body).to include('content_type' => 'text/x.misskeymarkdown', 'note' => source, 'display_name' => name, 'formatted_note' => include('wxw-mfm-spin'))
    get "/api/v1/accounts/#{user.account_id}"
    expect(response.parsed_body.fetch('emojis').pluck('shortcode')).to contain_exactly('cat', 'wave')
    get "/ap/users/#{user.account_id}", headers: { 'ACCEPT' => 'application/activity+json' }
    actor = response.parsed_body
    update = serialized_record_json(user.account.reload, ActivityPub::UpdateActorSerializer, adapter: ActivityPub::Adapter)
    [actor, update.fetch('object')].each do |record|
      expect(record).to include('name' => "\u200B:cat:\u200B:cat:\u200B :missing:", 'preferredUsername' => user.account.username, '_misskey_summary' => source)
      expect(record.fetch('summary')).to include('<i><strong>Hello</strong></i>')
      expect(record.fetch('summary')).to include('<ruby><strong>東京</strong><rp>(</rp><rt>とう きょう</rt><rp>)</rp></ruby>')
      expect(record.fetch('summary')).not_to include('wxw-mfm-')
      expect(record.fetch('tag').pluck('name')).to contain_exactly(':cat:', ':wave:')
      expect(CustomEmoji.from_text(record.fetch('name')).map(&:shortcode)).to eq(['cat'])
    end
    expect(actor.fetch('@context').grep(Hash).last).to include('_misskey_summary' => 'https://misskey-hub.net/ns#_misskey_summary')
    user.account.update!(display_name: actor.fetch('name'))
    expect(user.account.wxw_federated_display_name).to eq(actor.fetch('name'))
  end

  it 'rejects excessive nesting without changing the existing bio' do
    patch '/api/v1/profile', params: { note: source, content_type: 'text/x.misskeymarkdown' }, headers: headers, as: :json
    patch '/api/v1/profile', params: { note: ('$[spin ' * 25) + 'hi' + (']' * 25) }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    expect(user.account.reload.note).to eq(source)
  end

  it 'imports actor MFM and clears stale source on malformed, removed and empty updates' do
    webfinger = { subject: 'acct:alice@peer.example', links: [{ rel: 'self', type: 'application/activity+json', href: uri }] }
    stub_request(:get, 'https://peer.example/.well-known/webfinger?resource=acct:alice@peer.example')
      .to_return(body: webfinger.to_json, headers: { 'Content-Type' => 'application/jrd+json' })
    actor = { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'alice', 'inbox' => "#{uri}/inbox", 'name' => name,
              'summary' => '<p>HTML fallback</p>', '_misskey_summary' => source }
    icon = 'https://peer.example/cat.png'
    stub_request(:get, icon).to_return(body: attachment_fixture('emojo.png'), headers: { 'Content-Type' => 'image/png' })
    actor['tag'] = [{ 'type' => 'Emoji', 'id' => 'https://peer.example/emojis/cat', 'name' => ':cat:', 'icon' => { 'type' => 'Image', 'url' => icon } }]
    account = ActivityPub::ProcessAccountService.new.call(actor)
    expect(account.reload.note).to eq(actor['summary'])
    expect(account.wxw_note_settings['source']).to eq(source)
    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body).to include('note' => include('wxw-mfm-spin'), 'display_name' => name)
    expect(response.parsed_body.fetch('emojis').pluck('shortcode')).to eq(['cat'])

    ActivityPub::ProcessAccountService.new.call(actor.except('_misskey_summary', 'summary'), account: account, only_key: true)
    expect(account.reload.wxw_note_settings['source']).to eq(source)
    expect(account.note).to eq(actor['summary'])
    # A normal Actor refresh can replace the HTML while profile MFM is disabled.
    account.update_column(:note, '<p>New summary</p>')
    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body.fetch('note')).to eq('<p>New summary</p>')
    [{ '_misskey_summary' => ['wrong type'] }, { '_misskey_summary' => 'x' * (Account::NOTE_LENGTH_HARD_LIMIT + 1) }, {}].each do |attrs|
      ActivityPub::ProcessAccountService.new.call(actor, account: account)
      update = actor.except('_misskey_summary').merge(attrs)
      ActivityPub::Activity::Update.new({ 'type' => 'Update', 'actor' => uri, 'object' => update }, account).perform
      expect(account.reload.wxw_note_settings).to be_nil
      get "/api/v1/accounts/#{account.id}"
      expect(response.parsed_body.fetch('note')).to eq('<p>HTML fallback</p>')
    end
    ActivityPub::ProcessAccountService.new.call(actor.merge('summary' => '', '_misskey_summary' => ''), account: account)
    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body.fetch('note')).to eq('')
  end
end
