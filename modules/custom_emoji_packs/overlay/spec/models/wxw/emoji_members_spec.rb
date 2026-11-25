# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::EmojiMembers do
  it 'accepts mixed Twemoji graphemes and custom shortcodes, preserving skin tones and equivalent forms' do
    emoji = Fabricate(:custom_emoji)
    members, invalid = described_class.parse(":#{emoji.shortcode}:, 👍🏽🍮 ❤ ❤️ 👩‍💻 🇭🇰 1️⃣ :missing:")
    expect(members).to eq([emoji.id, '👍🏽', '🍮', '❤️', '👩‍💻', '🇭🇰', '1️⃣'])
    expect(invalid).to eq([':missing:'])
    expect(described_class.parse('not_an_emoji').last).to eq(['not_an_emoji'])
  end
end
