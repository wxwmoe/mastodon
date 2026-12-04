# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Auth::RegistrationsController do
  render_views

  let(:signup) do
    { account_attributes: { username: 'applicant' }, email: 'applicant@example.com',
      password: 'password123', password_confirmation: 'password123', agreement: 'true' }
  end
  let(:answers) { { 'question_1' => '  A friend recommended it. ', 'question_2' => 'Animation, comics, games and novels.', 'question_3' => 'Yes.' } }
  let(:full_answers) { { 'question_1' => '甲' * 663, 'question_2' => '乙' * 663, 'question_3' => '丙' * 663 } }

  before do
    Setting.registrations_mode = 'approved'
    Setting.require_invite_text = true
    request.env['devise.mapping'] = Devise.mappings[:user]
    session[:registration_form_time] = 5.seconds.ago
  end

  %w(en ja zh-CN zh-HK zh-TW).each do |locale|
    it "renders three labelled, required answers in #{locale}" do
      request.headers['Accept-Language'] = locale
      get :new

      page = response.parsed_body
      fields = page.at_css('fieldset[aria-describedby="registration-questions-hint"]')
      expect(fields.at_css('legend').text).to eq(I18n.t('wxw.registration_questions.title', locale: locale, fallback: false, raise: true))
      expect(fields.css('textarea[required][maxlength="420"]').size).to eq(3)
      expect(fields.text).to_not match(/%\{\w+\}/)
      Wxw::RegistrationQuestions::FIELDS.each_with_index do |field, index|
        input = fields.at_css("textarea[name='user[registration_answers][#{field}]']")
        question = I18n.t("wxw.registration_questions.#{field}", locale: locale, fallback: false, raise: true)
        expect(fields.at_css("label[for='#{input['id']}']").text)
          .to include("#{index + 1}. #{question}")
      end
      hint = fields.at_css('#registration-questions-hint')
      expect(hint.at_css('span[aria-hidden="true"]').text).to eq('🌸')
      expect(hint.text.squish).to eq("🌸 #{I18n.t('wxw.registration_questions.hint', locale: locale, fallback: false, raise: true)}")
    end
  end

  it 'saves one numbered review reason in question order' do
    post :create, params: { user: signup.merge(registration_answers: answers.to_a.reverse.to_h) }

    expect(User.find_by!(email: signup[:email]).invite_request.text)
      .to eq("1. A friend recommended it.\n2. Animation, comics, games and novels.\n3. Yes.")
  end

  it 'counts the application under the original dashboard web source' do
    start_at = Time.current
    post :create, params: { user: signup.merge(registration_answers: answers) }

    expect(User.find_by!(email: signup[:email]).created_by_application_id).to be_nil
    I18n.with_locale(:'zh-CN') do
      sources = Admin::Metrics::Dimension::SourcesDimension.new(start_at, Time.current, 8, nil)
      expect(sources.data).to include(key: 'web', human_key: I18n.t('admin.dashboard.website'), value: '1')
    end
  end

  it 'accepts a merged reason of exactly 2000 characters including numbering and newlines' do
    post :create, params: { user: signup.merge(registration_answers: full_answers) }

    expect(User.find_by!(email: signup[:email]).invite_request.text.size).to eq(2000)
  end

  it 'retains answers and shows the reason error when the merged text has 2001 characters' do
    post :create, params: { user: signup.merge(registration_answers: full_answers.merge('question_2' => '乙' * 664)) }

    page = response.parsed_body
    expect(page.at_css('textarea[name="user[registration_answers][question_1]"]').text.strip).to eq(full_answers['question_1'])
    expect(page.at_css('fieldset .error').text).to be_present
    expect(User.exists?(email: signup[:email])).to be(false)
  end

  it 'rejects the original free-text field with the web registration instruction' do
    request.headers['Accept-Language'] = 'zh-CN'
    post :create, params: { user: signup.merge(invite_request_attributes: { text: 'Plain client reason' }) }

    expect(response).to have_http_status(403)
    expect(response.body).to eq('请前往网页填写注册申请理由。')
    expect(User.exists?(email: signup[:email])).to be(false)
  end

  it 'returns the same instruction as JSON for a top-level reason' do
    post :create, format: :json, params: { reason: 'Plain client reason', locale: 'ja' }

    expect(response).to have_http_status(403)
    expect(response.parsed_body).to eq('error' => I18n.t('wxw.registration_questions.web_only', locale: :ja))
    expect(User.exists?(email: signup[:email])).to be(false)
  end

  it 'rejects a nested reason accompanied only by empty answers' do
    post :create, params: { user: signup.merge(reason: 'Plain client reason', registration_answers: { 'question_1' => ' ' }) }

    expect(response).to have_http_status(403)
    expect(User.exists?(email: signup[:email])).to be(false)
  end

  it 'builds the review reason exclusively from the numbered answers when both are supplied' do
    post :create, params: { user: signup.merge(invite_request_attributes: { text: 'Other text' }, registration_answers: answers) }

    expect(User.find_by!(email: signup[:email]).invite_request.text).to eq(Wxw::RegistrationQuestions.new(answers).to_reason)
  end

  it 'leaves per-question completeness to the browser' do
    post :create, params: { user: signup.merge(registration_answers: { 'question_2' => 'One answer' }) }

    expect(User.find_by!(email: signup[:email]).invite_request.text).to eq('2. One answer')
  end

  it 'leaves blank answers to the original reason validation' do
    post :create, params: { user: signup.merge(registration_answers: { 'question_1' => ' ', 'question_2' => '', 'question_3' => '' }) }

    expect(User.exists?(email: signup[:email])).to be(false)
  end

  it 'omits the questions for open registrations' do
    Setting.registrations_mode = 'open'
    get :new

    expect(response).to have_http_status(200)
    expect(response.body).to_not include('user[registration_answers]')
  end

  it 'accepts an open web registration without answers' do
    Setting.registrations_mode = 'open'
    post :create, params: { user: signup }

    expect(User.exists?(email: signup[:email])).to be(true)
  end

  it 'omits the questions for invitations that bypass approval' do
    role = Fabricate(:user_role, permissions: UserRole::FLAGS[:invite_bypass_approval])
    inviter = Fabricate(:user, role: role, invite_request_attributes: { text: 'Inviter application' })
    inviter.approve!
    invite = Fabricate(:invite, user: inviter)
    get :new, params: { invite_code: invite.code }

    expect(response).to have_http_status(200)
    expect(response.body).to_not include('user[registration_answers]')
  end
end
