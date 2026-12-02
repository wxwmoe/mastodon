# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Themed media galleries', :js do
  it 'shows a wide image in a 3:2 post preview and opens the original', :attachment_processing do
    status = Fabricate(:status)
    Fabricate(:media_attachment, status: status, account: status.account, file: attachment_fixture('text.png'))
    visit short_account_status_path(account_username: status.account.username, id: status.id)

    gallery = find('.media-gallery--layout-1')
    expect(gallery).to match_style('aspect-ratio' => '3 / 2')

    thumbnail = gallery.find('.media-gallery__item-thumbnail')
    original_url = thumbnail[:href]
    thumbnail.click
    expect(page).to have_css(".zoomable-image img[src=\"#{original_url}\"]")
  end

  it 'preserves the aspect ratio supplied by the composer and multi-image layouts' do
    visit root_path

    ratios = page.evaluate_script(<<~JS)
      ['compose-form__uploads media-gallery--layout-1', 'media-gallery--layout-2'].map(classes => {
        const gallery = document.createElement('div');
        gallery.className = 'media-gallery ' + classes;
        gallery.style.aspectRatio = '2 / 1';
        document.body.append(gallery);
        const ratio = getComputedStyle(gallery).aspectRatio;
        gallery.remove();
        return ratio;
      })
    JS
    expect(ratios).to eq(['2 / 1', '2 / 1'])
  end
end
