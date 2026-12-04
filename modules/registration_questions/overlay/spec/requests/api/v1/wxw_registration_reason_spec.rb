# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Web-only account registration' do
  let(:token) { Fabricate(:client_credentials_token, application: Fabricate(:application), scopes: 'read write') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:registration) do
    { username: 'applicant', password: 'password123', email: 'applicant@example.com', agreement: true, reason: 'A free-form application.' }
  end

  before do
    Setting.registrations_mode = 'approved'
    Setting.require_invite_text = true
  end

  %w(en ja zh-CN zh-HK zh-TW).each do |locale|
    it "rejects direct registration in the client's requested language (#{locale})" do
      post '/api/v1/accounts', headers: headers.merge('Accept-Language' => "#{locale},fr;q=0.3"), params: registration.merge(locale: 'en')

      expect(response).to have_http_status(403)
      expect(response.parsed_body).to eq('error' => I18n.t('wxw.registration_questions.web_only', locale: locale, fallback: false, raise: true))
      expect(User.exists?(email: registration[:email])).to be(false)
    end
  end

  it 'uses the registration locale when no language header was sent' do
    post '/api/v1/accounts', headers: headers, params: registration.merge(locale: 'zh-CN')

    expect(response).to have_http_status(403)
    expect(response.parsed_body).to eq('error' => '请前往网页填写注册申请理由。')
  end

  it 'falls back to the instance language for an unrecognized locale' do
    post '/api/v1/accounts', headers: headers, params: registration.merge(locale: 'unknown')

    expect(response).to have_http_status(403)
    expect(response.parsed_body).to eq('error' => I18n.t('wxw.registration_questions.web_only', locale: I18n.default_locale))
  end

  it 'rejects direct registration even with numbered answers and open signups' do
    Setting.registrations_mode = 'open'
    post '/api/v1/accounts', headers: headers, params: registration.except(:reason).merge(registration_answers: { 'question_1' => 'An answer' })

    expect(response).to have_http_status(403)
    expect(User.exists?(email: registration[:email])).to be(false)
  end

  it 'retains the upstream authentication error for an unauthorized request' do
    post '/api/v1/accounts', params: registration

    expect(response).to have_http_status(401)
  end
end
