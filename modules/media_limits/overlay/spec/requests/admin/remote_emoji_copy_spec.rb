# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Copying a remote custom emoji', :attachment_processing do
  it 'shows a validation message and preserves an existing local emoji when the GIF canvas is too large' do
    sign_in Fabricate(:admin_user)
    local = Fabricate(:custom_emoji)
    filename = local.image_file_name
    remote = Fabricate(:custom_emoji, shortcode: local.shortcode, domain: 'remote.example', image: attachment_fixture('avatar.gif'))
    stub_const('Attachmentable::GIF_MATRIX_LIMIT', (128 * 128) - 1)

    post batch_admin_custom_emojis_path, params: { copy: '1', form_custom_emoji_batch: { custom_emoji_ids: [remote.id] } }

    expect(response).to redirect_to(admin_custom_emojis_path)
    expect(flash[:alert]).to include('128x128')
    expect(local.reload.image_file_name).to eq(filename)
  end
end
