# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::ProcessAccountService do
  let(:uri) { 'https://cat.example/users/123' }
  let(:actor) do
    { 'id' => uri, 'type' => 'Person', 'preferredUsername' => 'alice', 'inbox' => "#{uri}/inbox", 'isCat' => true }
  end

  before do
    webfinger = { subject: 'acct:alice@cat.example', links: [{ rel: 'self', type: 'application/activity+json', href: uri }] }
    stub_request(:get, 'https://cat.example/.well-known/webfinger?resource=acct:alice@cat.example')
      .to_return(body: webfinger.to_json, headers: { 'Content-Type' => 'application/jrd+json' })
  end

  it 'stores the flag on discovery and follows later actor updates' do
    account = described_class.new.call(actor)
    expect(account.reload).to be_is_cat

    [false, true].each do |value|
      activity = { 'type' => 'Update', 'actor' => uri, 'object' => actor.merge('isCat' => value) }
      ActivityPub::Activity::Update.new(activity, account).perform
      expect(account.reload.is_cat).to eq(value)
    end
  end

  it 'only enables ears for a JSON boolean true and ignores key-only refreshes' do
    account = described_class.new.call(actor)
    described_class.new.call(actor.except('isCat'), account: account, only_key: true)
    expect(account.reload).to be_is_cat

    described_class.new.call(actor.except('isCat'), account: account)
    expect(account.reload).not_to be_is_cat

    described_class.new.call(actor.merge('isCat' => 'true'), account: account)
    expect(account.reload).not_to be_is_cat
  end
end
