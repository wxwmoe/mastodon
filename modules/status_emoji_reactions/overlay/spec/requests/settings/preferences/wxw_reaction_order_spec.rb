# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Reaction preferences' do
  let(:user) { Fabricate(:user, locale: 'zh-CN') }
  let(:key) { 'web.wxw_reaction_order' }
  let(:selector) { "input[type=radio][name='user[settings_attributes][#{key}]']" }
  let(:button_key) { 'web.wxw_favourite_button' }
  let(:button_selector) { "input[type=radio][name='user[settings_attributes][#{button_key}]']" }
  let(:bar_key) { 'web.wxw_reaction_bar' }
  let(:bar_selector) { "input[type=radio][name='user[settings_attributes][#{bar_key}]']" }

  before { sign_in user }

  it 'orders the reaction preferences and defaults to direct favouriting with automatic bar visibility' do
    get settings_preferences_appearance_path
    page = response.parsed_body
    fields = page.css('input[type=radio]').pluck('name').uniq
    expect(fields[fields.index('user[settings_attributes][web.emoji_style]'), 6]).to eq(
      %w(web.emoji_style web.wxw_emoji_group_expansion web.wxw_favourite_button web.wxw_reaction_bar web.wxw_reaction_order web.wxw_reaction_merge).map { |name| "user[settings_attributes][#{name}]" }
    )
    expect(page.text).to include('表情选择器分组', '自动展开收藏表情，没有收藏夹时展开所有分组。',
                                 '喜欢按钮行为', '选择「直接喜欢」后，点一下表示喜欢，再点一下取消。',
                                 '自动优先使用 Twemoji，没有对应图片时使用原生。', '表情回应栏排序',
                                 '自动优先展示计数靠前的回应，同计数下按到达排序。')
    modes = page.css(button_selector)
    expect(modes.pluck('value')).to eq %w(direct tray)
    expect(modes.map { |mode| page.at_css("label[for='#{mode['id']}']").text }).to eq %w(直接喜欢 打开回应托盘)
    expect(page.at_css("#{button_selector}[checked]")['value']).to eq 'direct'
    expect(InitialStateSerializer.new(InitialStatePresenter.new(current_account: user.account)).meta[:wxw_favourite_button]).to eq 'direct'
    visibility = page.css(bar_selector)
    expect(visibility.pluck('value')).to eq %w(auto always never)
    expect(visibility.map { |mode| page.at_css("label[for='#{mode['id']}']").text }).to eq %w(自动 始终显示 始终隐藏)
    expect(page.at_css("#{bar_selector}[checked]")['value']).to eq 'auto'
    expect(InitialStateSerializer.new(InitialStatePresenter.new(current_account: user.account)).meta[:wxw_reaction_bar]).to eq 'auto'
    buttons = page.css(selector)
    expect(buttons.pluck('value')).to eq %w(auto arrival count available)
    expect(buttons.map { |button| page.at_css("label[for='#{button['id']}']").text }).to eq %w(自动 到达序 计数序 可用优先)
    expect(page.at_css("#{selector}[checked]")['value']).to eq 'auto'
  end

  it 'defaults to contextual grouping and saves the grouping preference independently of ordering' do
    merge_key = 'web.wxw_reaction_merge'
    options = "input[type=radio][name='user[settings_attributes][#{merge_key}]']"
    get settings_preferences_appearance_path
    page = response.parsed_body
    expect(page.text).to include('表情回应栏合并')
    expect(page.css(options).map { |mode| page.at_css("label[for='#{mode['id']}']").text }).to eq %w(自动 始终合并 分开显示)
    expect(page.at_css("#{options}[checked]")['value']).to eq 'auto'
    %w(always never auto).each do |mode|
      put settings_preferences_appearance_path, params: { user: { settings_attributes: { merge_key => mode } } }
      expect(response).to redirect_to(settings_preferences_appearance_path)
      presenter = InitialStatePresenter.new(current_account: user.reload.account)
      expect(InitialStateSerializer.new(presenter).meta).to include(wxw_reaction_merge: mode, wxw_reaction_order: 'auto')
    end
  end

  it 'saves bar visibility independently of the favourite button' do
    user.settings[button_key] = 'tray'
    user.save!
    %w(always never auto).each do |value|
      put settings_preferences_appearance_path, params: { user: { settings_attributes: { bar_key => value } } }
      expect(response).to redirect_to(settings_preferences_appearance_path)
      follow_redirect!
      expect(response.parsed_body.at_css("#{bar_selector}[checked]")['value']).to eq value
      presenter = InitialStatePresenter.new(current_account: user.reload.account)
      expect(InitialStateSerializer.new(presenter).meta).to include(wxw_reaction_bar: value, wxw_favourite_button: 'tray')
    end
  end

  it 'saves either favourite button mode and sends the saved choice to the web client' do
    %w(direct tray).each do |value|
      put settings_preferences_appearance_path, params: { user: { settings_attributes: { button_key => value } } }
      expect(response).to redirect_to(settings_preferences_appearance_path)
      follow_redirect!
      expect(response.parsed_body.at_css("#{button_selector}[checked]")['value']).to eq value
      presenter = InitialStatePresenter.new(current_account: user.reload.account)
      expect(InitialStateSerializer.new(presenter).meta[:wxw_favourite_button]).to eq value
    end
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
