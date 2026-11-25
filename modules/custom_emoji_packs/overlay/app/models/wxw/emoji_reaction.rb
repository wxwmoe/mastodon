# frozen_string_literal: true

class Wxw::EmojiReaction < ApplicationRecord
  self.table_name = 'wxw_emoji_reactions'

  belongs_to :pack, class_name: 'Wxw::EmojiPack', inverse_of: :tray_members
  belongs_to :custom_emoji, optional: true

  scope :in_display_order, -> { order(:position, :id) }

  def emoji
    name || custom_emoji
  end
end
