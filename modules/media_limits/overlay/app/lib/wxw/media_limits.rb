# frozen_string_literal: true

module Wxw::MediaLimits
  REMOTE_EMOJI_SIZE = 2.megabytes
  REMOTE_ACCOUNT_IMAGE_SIZE = 16.megabytes
  REMOTE_GIF_MATRIX_LIMIT = 15_000_000

  def self.emoji_size(emoji)
    emoji.local? ? CustomEmoji::LIMIT : REMOTE_EMOJI_SIZE
  end

  def self.account_image_size(account, local_limit)
    account.local? ? local_limit : REMOTE_ACCOUNT_IMAGE_SIZE
  end

  def self.gif_matrix_limit(attachment)
    owner = attachment.instance
    case attachment.name
    when :image
      return REMOTE_GIF_MATRIX_LIMIT if owner.is_a?(CustomEmoji) && !owner.local?
    when :avatar, :header
      return REMOTE_GIF_MATRIX_LIMIT if owner.is_a?(Account) && !owner.local?
    end

    Attachmentable::GIF_MATRIX_LIMIT
  end
end
