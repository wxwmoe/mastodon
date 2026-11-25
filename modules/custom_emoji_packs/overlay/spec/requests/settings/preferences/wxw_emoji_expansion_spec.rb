# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Emoji picker group preferences' do
  let(:user) { Fabricate(:user) }
  let(:key) { 'web.wxw_emoji_group_expansion' }

  before { sign_in user }

  it 'offers all three modes and passes only the selected ordinary collections to automatic mode' do
    get settings_preferences_appearance_path
    buttons = response.parsed_body.css("input[type=radio][name='user[settings_attributes][#{key}]']")
    expect(buttons.pluck('value')).to eq %w(auto collapsed expanded)
    expect(buttons.find { |b| b['checked'] }['value']).to eq 'auto'

    pack = Wxw::EmojiPack.create!(user: user, name: 'Favorites')
    pack.favorites.create!(custom_emoji: Fabricate(:custom_emoji, shortcode: 'cat'))
    pack.favorites.create!(custom_emoji: Fabricate(:custom_emoji, shortcode: 'hidden', visible_in_picker: false))
    Wxw::EmojiPack.create!(user: user, name: 'Palette', role: :reaction).add_tray_members!(['❤️'])

    %w(collapsed expanded auto).each do |mode|
      put settings_preferences_appearance_path, params: { user: { settings_attributes: { key => mode } } }
      expect(response).to redirect_to(settings_preferences_appearance_path)
      meta = InitialStateSerializer.new(InitialStatePresenter.new(current_account: user.reload.account)).meta
      expect(meta[:wxw_emoji_group_expansion]).to eq mode
      expect(meta[:wxw_emoji_favorite_samples]).to eq(mode == 'auto' ? ['cat'] : nil)
    end
    user.settings[Wxw::EmojiPack::PICKS_KEY] = '[]'
    user.save!
    expect(Wxw::EmojiPack.picker_favorite_samples(user)).to be_empty
  end
end
