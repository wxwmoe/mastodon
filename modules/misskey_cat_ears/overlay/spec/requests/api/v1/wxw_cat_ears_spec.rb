# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Cat ears in account profiles' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts write:accounts'

  let(:account) { user.account }

  it 'advertises cat ears only in /api/v2/instance' do
    get '/api/v2/instance'
    expect(response.parsed_body.dig('configuration', 'accounts', 'wxw_is_cat')).to be(true)

    get '/api/v1/instance'
    expect(response.parsed_body.fetch('configuration').fetch('accounts')).not_to have_key('wxw_is_cat')
  end

  it 'publishes profile toggles, preserves them across unrelated edits and accepts an explicit opt-out' do
    get '/api/v1/profile', headers: headers
    expect(response.parsed_body).to include('is_cat' => false)

    expect { patch '/api/v1/profile', params: { is_cat: true }, headers: headers, as: :json }
      .to enqueue_sidekiq_job(ActivityPub::UpdateDistributionWorker).with(account.id)
    expect(response.parsed_body).to include('is_cat' => true)

    patch '/api/v1/accounts/update_credentials', params: { display_name: 'Alice' }, headers: headers
    expect(response.parsed_body).to include('is_cat' => true)

    get "/api/v1/accounts/#{account.id}"
    expect(response.parsed_body).to include('is_cat' => true)

    get "/ap/users/#{account.id}", headers: { 'ACCEPT' => 'application/activity+json' }
    expect(response.parsed_body).to include('isCat' => true)
    expect(response.parsed_body.fetch('@context').grep(Hash).last).to include('isCat' => 'https://misskey-hub.net/ns#isCat')

    patch '/api/v1/accounts/update_credentials', params: { is_cat: false }, headers: headers, as: :json
    expect(response.parsed_body).to include('is_cat' => false)
    update = serialized_record_json(account.reload, ActivityPub::UpdateActorSerializer, adapter: ActivityPub::Adapter)
    expect(update).to include('type' => 'Update', 'object' => a_hash_including('isCat' => false))
  end

  it 'keeps the previous value on a failed profile edit' do
    patch '/api/v1/profile', params: { is_cat: true, note: 'x' * (Account::NOTE_LENGTH_LIMIT + 1) }, headers: headers
    expect(response).to have_http_status(422)
    expect(account.reload).not_to be_is_cat
  end
end
