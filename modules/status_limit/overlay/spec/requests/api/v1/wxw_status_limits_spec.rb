# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Status and poll limits', :aggregate_failures do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  it 'advertises both limits and enforces them when posting' do
    get '/api/v2/instance'
    configuration = response.parsed_body.fetch('configuration')
    expect(configuration.dig('statuses', 'max_characters')).to eq(20_000)
    expect(configuration.dig('polls', 'max_options')).to eq(16)

    text = '猫' * 20_000
    options = (1..16).map(&:to_s)
    post '/api/v1/statuses', params: { status: text, poll: { options: options, expires_in: 1.day.to_i } }, headers: headers, as: :json
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.dig('poll', 'options').pluck('title')).to eq(options)

    post '/api/v1/statuses', params: { status: "#{text}猫" }, headers: headers, as: :json
    expect(response).to have_http_status(422)
    post '/api/v1/statuses', params: { status: 'Vote', poll: { options: options + ['17'], expires_in: 1.day.to_i } }, headers: headers, as: :json
    expect(response).to have_http_status(422)
  end
end
