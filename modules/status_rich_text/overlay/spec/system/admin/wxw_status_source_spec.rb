# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin status source', :js do
  it 'reveals the separate source with the content warning and scrolls long lines within the code block' do
    admin = Fabricate(:admin_user)
    admin.update!(settings_attributes: { 'theme' => 'default', 'web.color_scheme' => 'dark', 'web.contrast' => 'high' })
    sign_in admin
    post = Fabricate(:status, spoiler_text: 'Spoilers', text: 'Long Markdown line ' * 24, wxw_content_type: 'text/markdown')
    visit admin_account_status_path(post.account_id, post)

    expect(page).to have_css('.wxw-status-source[hidden]', visible: :hidden)
    warning = find('.status__card > details > summary')
    warning.click
    theme_colors = find('html').style('scrollbar-color')
    within('.wxw-status-source:not([hidden])') do
      code_block = find('pre')
      expect(code_block.evaluate_script('this.scrollWidth > this.clientWidth')).to be(true)
      expect(code_block).to match_style('scrollbar-width' => 'thin')
      expect(code_block.style('scrollbar-color')).to eq theme_colors
      expect(page).to have_text('text/markdown')
    end
    warning.click
    expect(page).to have_css('.wxw-status-source[hidden]', visible: :hidden)
  end
end
