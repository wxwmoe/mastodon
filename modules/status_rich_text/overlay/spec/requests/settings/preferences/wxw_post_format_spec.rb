# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Posting format preferences' do
  let(:user) { Fabricate(:user) }

  before { sign_in user }

  it 'offers the available formats in editor order with plain text selected for both defaults' do
    get settings_preferences_posting_defaults_path

    expect(response).to have_http_status(200)
    document = Nokogiri::HTML(response.body)
    formats = [['plain', 'Plain text'], ['markdown', 'Markdown'], ['html', 'HTML']]
    formats.insert(1, ['mfm', 'Misskey MFM']) if defined?(Wxw::MisskeyMfm)
    editor_id = 'user_settings_attributes_wxw_default_post_format'
    client_id = 'user_settings_attributes_wxw_default_api_post_format'
    [editor_id, client_id].each do |id|
      options = document.css("##{id} option")
      expect(options.map { |option| [option['value'], option.text] }).to eq formats
      expect(options.find { |option| option['selected'] }['value']).to eq 'plain'
    end

    fields = document.css('select, input').map { |field| field['id'] }
    expect(fields.index(editor_id)).to be > fields.index('user_settings_attributes_default_language')
    expect(fields.index(editor_id)).to be < fields.index(client_id)
    expect(fields.index(client_id)).to be < fields.index('user_settings_attributes_default_sensitive')

    presenter = InitialStatePresenter.new(current_account: user.account)
    expect(InitialStateSerializer.new(presenter).compose[:default_format]).to eq 'plain'
  end

  it 'saves the web and client choices independently and initializes the editor from its own preference' do
    formats = Wxw::PostFormat::CONTENT_TYPES.keys
    formats.zip(formats.rotate).each do |editor, client|
      put settings_preferences_posting_defaults_path, params: {
        user: { settings_attributes: { wxw_default_post_format: editor, wxw_default_api_post_format: client } },
      }

      expect(response).to redirect_to(settings_preferences_posting_defaults_path)
      expect(user.reload.settings['wxw_default_post_format']).to eq editor
      expect(user.settings['wxw_default_api_post_format']).to eq client
      presenter = InitialStatePresenter.new(current_account: user.account)
      expect(InitialStateSerializer.new(presenter).compose[:default_format]).to eq editor

      get settings_preferences_posting_defaults_path

      expect(response).to have_http_status(200)
      document = Nokogiri::HTML(response.body)
      expect(document.at_css('#user_settings_attributes_wxw_default_post_format option[selected]')['value']).to eq editor
      expect(document.at_css('#user_settings_attributes_wxw_default_api_post_format option[selected]')['value']).to eq client
    end
  end
end
