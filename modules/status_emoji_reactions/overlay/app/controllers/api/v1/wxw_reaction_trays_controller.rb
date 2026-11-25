# frozen_string_literal: true

class Api::V1::WxwReactionTraysController < Api::BaseController
  DEFAULT_TRAY = %w(👍 ❤️ 😆 🤔 😮 🎉 💢 😥 😇 🍮).freeze

  before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: :show
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: :create
  before_action :require_user!

  # The palette follows the bearer token. The parent varies on Authorization.
  skip_after_action :enforce_cache_control!, only: :show, if: -> { doorkeeper_token && [200, 304].include?(response.status) }

  def show
    pack = trays.first
    rows = pack ? tray_rows(pack) : DEFAULT_TRAY.map { |name| { name: name } }
    json = rows.to_json
    expires_in 0.seconds, public: false, must_revalidate: true
    render json: json if stale?(etag: [current_user.id, json], template: false)
  end

  def create
    pack = current_user.with_lock do
      trays.first || trays.create!(name: I18n.t('wxw_reactions.tray')).tap { |tray| tray.add_tray_members!(DEFAULT_TRAY) }
    end
    render json: { edit_url: edit_settings_preferences_emoji_favorite_path(pack) }
  end

  private

  def trays
    Wxw::EmojiPack.where(user: current_user, reaction_tray: true)
  end

  def tray_rows(pack)
    members = pack.tray_members.in_display_order.pluck(:custom_emoji_id, :name)
    assets = CustomEmoji.listed.where(id: members.filter_map(&:first)).index_by(&:id)
    members.filter_map do |id, name|
      if name
        { name: name }
      elsif (emoji = assets[id])
        { name: emoji.shortcode }.merge(Wxw::StatusReaction.asset(emoji))
      end
    end
  end
end
