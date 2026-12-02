# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Instance primary languages' do
  fallback_settings = [nil, ' , zz, zh-CN, ']

  %w(/api/v1/instance /api/v2/instance).each do |path|
    it "returns the configured languages in order at #{path}" do
      ClimateControl.modify(WXW_INSTANCE_LANGUAGES: ' ZH, ja, zz, en, zh ') { get path }

      expect(response).to have_http_status(200)
      expect(response.parsed_body.fetch('languages')).to eq(%w(zh ja en))
    end

    fallback_settings.each do |value|
      it "returns the site default at #{path} when WXW_INSTANCE_LANGUAGES is #{value.inspect}" do
        ClimateControl.modify(WXW_INSTANCE_LANGUAGES: value) { get path }

        expect(response.parsed_body.fetch('languages')).to eq([I18n.default_locale.to_s])
      end
    end
  end

  it 'uses the site locale for the default thumbnail when Chinese is listed first' do
    ClimateControl.modify(WXW_INSTANCE_LANGUAGES: 'zh,ja,en') { get '/api/v2/instance' }

    expect(response.parsed_body.dig('thumbnail', 'description'))
      .to eq(I18n.t('about.default_thumbnail_description', locale: I18n.default_locale))
  end
end
