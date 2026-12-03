# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Profile limits', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'read:accounts write:accounts'

  let(:bio) { '猫' * 1_500 }

  it 'advertises the account limits to clients' do
    get '/api/v2/instance'
    expect(response.parsed_body.dig('configuration', 'accounts')).to include(
      'max_display_name_length' => 100, 'max_note_length' => 1_500, 'max_profile_fields' => 20, 'max_pinned_statuses' => 10
    )
  end

  it 'accepts a 1500-character bio in the profile editor' do
    patch '/api/v1/profile', params: { note: bio }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.fetch('note')).to eq(bio)
  end

  it 'applies the same bio boundary to client updates' do
    patch '/api/v1/accounts/update_credentials', params: { note: bio }, headers: headers
    expect(response).to have_http_status(:success)

    patch '/api/v1/accounts/update_credentials', params: { note: "#{bio}猫" }, headers: headers
    expect(response).to have_http_status(422)
    expect(user.account.reload.note).to eq(bio)
  end

  it 'accepts a 100-character display name and preserves it after a rejected edit' do
    name = '夏' * 100
    patch '/api/v1/profile', params: { display_name: name }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.fetch('display_name')).to eq(name)

    patch '/api/v1/accounts/update_credentials', params: { display_name: "#{name}冬" }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    expect(user.account.reload.display_name).to eq(name)
  end

  it 'stores twenty profile fields in order and rejects the twenty-first' do
    fields = Array.new(20) { |i| { name: "Field #{i + 1}", value: i.to_s } }
    patch '/api/v1/profile', params: { fields_attributes: fields }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.fetch('fields').pluck('name')).to eq(fields.pluck(:name))

    patch '/api/v1/accounts/update_credentials', params: { fields_attributes: fields + [{ name: 'Extra', value: 'x' }] }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    expect(user.account.reload.fields.map(&:name)).to eq(fields.pluck(:name))
  end

  it 'allows the tenth pin and rejects the eleventh' do
    Fabricate.times(9, :status_pin, account: user.account)
    tenth = Fabricate(:status, account: user.account)
    post "/api/v1/statuses/#{tenth.id}/pin", headers: headers
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.fetch('pinned')).to be(true)

    extra = Fabricate(:status, account: user.account)
    post "/api/v1/statuses/#{extra.id}/pin", headers: headers
    expect(response).to have_http_status(422)
    expect(user.account.status_pins.count).to eq(10)
  end
end
