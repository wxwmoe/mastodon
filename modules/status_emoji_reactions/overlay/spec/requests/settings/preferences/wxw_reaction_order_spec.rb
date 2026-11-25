# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Reaction order preferences' do
  let(:user) { Fabricate(:user, locale: 'zh-CN') }
  let(:key) { 'web.wxw_reaction_order' }
  let(:selector) { "input[type=radio][name='user[settings_attributes][#{key}]']" }

  before { sign_in user }

  it 'places the shared group preference and reaction order after the emoji style' do
    get settings_preferences_appearance_path
    page = response.parsed_body
    fields = page.css('input[type=radio]').pluck('name').uniq
    expect(fields[fields.index('user[settings_attributes][web.emoji_style]'), 3]).to eq(
      %w(web.emoji_style web.wxw_emoji_group_expansion web.wxw_reaction_order).map { |name| "user[settings_attributes][#{name}]" }
    )
    expect(page.text).to include('表情选择器分组', '自动展开收藏表情，没有收藏夹时展开所有分组。',
                                 '自动优先使用 Twemoji，没有对应图片时使用原生。', '表情回应栏排序',
                                 '自动优先展示计数靠前的回应，同计数下按到达排序。')
    buttons = page.css(selector)
    expect(buttons.pluck('value')).to eq %w(auto arrival count available)
    expect(buttons.map { |button| page.at_css("label[for='#{button['id']}']").text }).to eq %w(自动 到达序 计数序 可用优先)
    expect(page.at_css("#{selector}[checked]")['value']).to eq 'auto'
  end

  it 'preserves an existing available-first choice until the new preference is saved' do
    user.settings.as_json[:'web.wxw_available_reactions_first'] = true
    user.save!
    get settings_preferences_appearance_path
    expect(response.parsed_body.at_css("#{selector}[checked]")['value']).to eq 'available'

    %w(arrival count available auto).each do |value|
      put settings_preferences_appearance_path, params: { user: { settings_attributes: { key => value } } }
      expect(response).to redirect_to(settings_preferences_appearance_path)
      follow_redirect!
      expect(response.parsed_body.at_css("#{selector}[checked]")['value']).to eq value
      expect(user.reload.settings[key]).to eq value
      presenter = InitialStatePresenter.new(current_account: user.account)
      expect(InitialStateSerializer.new(presenter).meta[:wxw_reaction_order]).to eq value
    end
  end
end
