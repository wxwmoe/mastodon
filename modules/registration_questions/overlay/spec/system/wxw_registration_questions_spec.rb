# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Registration review questions', :js do
  before { Setting.registrations_mode = 'approved' }

  it 'separates the title from the answers and limits each answer to 420 characters' do
    visit new_user_registration_path

    intro = find('p.lead').style('font-size', 'margin-bottom')
    expect(find('.wxw-registration-divider')).to match_style(
      'margin-top' => '35px',
      'margin-bottom' => '33px',
      'color' => first('textarea').style('border-top-color').fetch('border-top-color'),
      'background-size' => '11px 3px'
    )
    within('fieldset[aria-describedby="registration-questions-hint"]') do
      answers = all('textarea', count: 3)
      expect(find('legend')).to match_style(
        'font-size' => intro.fetch('font-size'),
        'margin-bottom' => intro.fetch('margin-bottom')
      )

      answers.each do |answer|
        answer.fill_in(with: '字' * 421)
        expect(answer.value).to eq('字' * 420)
        expect(answer.evaluate_script('this.scrollHeight > this.clientHeight')).to be(true)
        expect(answer).to match_style('scrollbar-width' => 'thin')
      end
    end
  end

  it 'shows the duplicate reason, retains each answer and accepts a corrected application' do
    skip 'Requires the registration reason deduplication module' unless defined?(Wxw::RegistrationReasonDedup)

    answers = ["I read the local timeline.\nA friend invited me.", 'Animation, comics, games and novels.', 'Yes.']
    using_session(:first_applicant) do
      apply_with_answers('first_applicant', answers)
      expect(page).to have_current_path(auth_setup_path)
      expect(User.find_by!(email: 'first_applicant@example.com')).to_not be_approved
    end

    apply_with_answers('applicant', answers)

    within('.wxw-registration-questions') do
      message = I18n.t('activerecord.errors.models.user_invite_request.attributes.text.taken')
      expect(message).to include("\n")
      expect(find('[role="alert"] .error').evaluate_script('this.innerText')).to eq(message)
      answers.each_with_index { |answer, i| expect(page).to have_field("user_registration_answers_question_#{i + 1}", with: answer) }
    end
    expect(User.exists?(email: 'applicant@example.com')).to be(false)

    fill_in 'user_registration_answers_question_1', with: 'I would like to join the illustration discussions.'
    fill_in 'user_password', with: 'Test.123.Pass'
    fill_in 'user_password_confirmation', with: 'Test.123.Pass'
    click_on I18n.t('auth.apply_for_account')

    expect(page).to have_current_path(auth_setup_path)
    expect(User.find_by!(email: 'applicant@example.com').invite_request.text)
      .to eq("1. I would like to join the illustration discussions.\n2. #{answers[1]}\n3. #{answers[2]}")
  end

  it 'requires nonblank text in each answer before the browser submits' do
    apply_with_answers('artist', ["Friends' drawings.", " \n　", 'Yes.'])

    expect(page).to have_css('#user_registration_answers_question_2:invalid:focus')
    expect(User.exists?(email: 'artist@example.com')).to be(false)

    fill_in 'user_registration_answers_question_2', with: "Animation and comics,\ngames and novels."
    click_on I18n.t('auth.apply_for_account')

    expect(page).to have_current_path(auth_setup_path)
    expect(User.find_by!(email: 'artist@example.com').invite_request.text.lines.map(&:strip))
      .to eq(["1. Friends' drawings.", '2. Animation and comics,', 'games and novels.', '3. Yes.'])
  end

  def apply_with_answers(username, answers)
    visit new_user_registration_path
    travel_to 10.seconds.from_now
    fill_in 'user_account_attributes_username', with: username
    fill_in 'user_email', with: "#{username}@example.com"
    fill_in 'user_password', with: 'Test.123.Pass'
    fill_in 'user_password_confirmation', with: 'Test.123.Pass'
    answers.each_with_index { |answer, i| fill_in "user_registration_answers_question_#{i + 1}", with: answer }
    check 'user_agreement'
    click_on I18n.t('auth.apply_for_account')
  end
end
