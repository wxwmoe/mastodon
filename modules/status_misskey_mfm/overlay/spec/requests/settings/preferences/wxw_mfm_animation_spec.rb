# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'MFM animation preferences' do
  let(:user) { Fabricate(:user) }

  before { sign_in user }

  it 'defaults to the system preference and offers independent playback choices' do
    get settings_preferences_appearance_path

    radios = response.parsed_body.css('input[type="radio"][name="user[settings_attributes][web.wxw_mfm_animation]"]')
    expect(radios.pluck('value')).to eq %w(system on off)
    expect(radios.find { |radio| radio['checked'] }['value']).to eq 'system'
  end

  it 'persists each choice and passes it to the reader independently of reduced transitions' do
    %w(on off system).each do |mode|
      put settings_preferences_appearance_path, params: {
        user: { settings_attributes: { 'web.wxw_mfm_animation' => mode, 'web.reduce_motion' => '1' } },
      }

      expect(response).to redirect_to(settings_preferences_appearance_path)
      expect(user.reload.settings['web.wxw_mfm_animation']).to eq mode
      presenter = InitialStatePresenter.new(current_account: user.account)
      expect(InitialStateSerializer.new(presenter).meta).to include(wxw_mfm_animation: mode, reduce_motion: true)
    end
  end
end
