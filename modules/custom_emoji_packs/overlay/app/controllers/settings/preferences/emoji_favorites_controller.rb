# frozen_string_literal: true

class Settings::Preferences::EmojiFavoritesController < Settings::Preferences::BaseController
  before_action :set_pack, only: [:edit, :update, :reorder]

  def index
    @packs = ordered_favorites.partition(&:reaction?).flatten(1)
    return render 'settings/preferences/emoji_packs/bulk_sort', locals: { favorites: true } if params[:sort] == '1'

    @sortable_count = @packs.count(&:favorite?)
    @packs = @pagination = Kaminari.paginate_array(@packs).page(params[:page]).per(CustomEmoji.default_per_page)
    @pack_icons = ::Wxw::EmojiPack.icon_emojis_for(@packs)
    @picked_ids = ::Wxw::EmojiPack.picked_ids(current_user)&.to_set
  end

  def refresh_icons
    current_user.with_lock { favorite_scope.refresh_icons! }
    redirect_to settings_preferences_emoji_favorites_path, notice: t('generic.changes_saved_msg')
  end

  def new
    @emoji_ids = submitted_ids(:emoji_ids)
    @pack = ::Wxw::EmojiPack.favorite.new(user: current_user)
  end

  def edit; end

  def create
    @emoji_ids = submitted_ids(:emoji_ids)
    @pack = ::Wxw::EmojiPack.favorite.new(resource_params.merge(user: current_user))
    if current_user.with_lock { @pack.save }
      destination = if params[:return_to_choose] == '1'
                      choose_settings_preferences_emoji_favorites_path(emoji_ids: @emoji_ids, target_pack_id: @pack.id, shortcodes: params[:shortcodes].to_s, native: Array(params[:native]).grep(String), remove: params[:operation] == 'remove' ? '1' : nil)
                    else
                      settings_preferences_emoji_favorites_path
                    end
      redirect_to destination, notice: t('generic.changes_saved_msg')
    else
      render :new, status: 422
    end
  end

  def update
    saved = current_user.with_lock { @pack.with_lock { @pack.update(resource_params) } }
    if saved
      redirect_to settings_preferences_emoji_favorites_path, notice: t('generic.changes_saved_msg')
    else
      render :edit, status: 422
    end
  end

  def reorder
    order = JSON.parse(params.expect(:member_order))
    current_user.with_lock { @pack.with_lock { @pack.reorder_members!(order) } }
    redirect_to search_settings_preferences_emoji_packs_path(pack_id: @pack.id), notice: t('generic.changes_saved_msg')
  rescue JSON::ParserError, TypeError
    raise ActionController::BadRequest
  end

  def batch
    action = %w(enable disable delete).find { |name| params.key?(name) }
    raise ActionController::BadRequest unless action

    current_user.with_lock do
      ids = submitted_ids(:pack_ids)
      return redirect_to settings_preferences_emoji_favorites_path, alert: t('wxw_emoji.admin.packs.no_selection') if ids.empty?
      packs = favorite_scope.where(id: ids).order(:id).to_a
      raise ActionController::BadRequest unless packs.size == ids.size

      if action == 'delete'
        packs.each do |pack|
          pack.user = current_user
          pack.with_lock { pack.destroy! }
        end
      else
        ordinary_ids = packs.select(&:favorite?).map(&:id)
        return redirect_to settings_preferences_emoji_favorites_path, alert: t('wxw_emoji.favorites.choose_ordinary') if ordinary_ids.empty?

        picks = ::Wxw::EmojiPack.picked_ids(current_user) || ::Wxw::EmojiPack.default_selection(current_user).map(&:id)
        updated = action == 'enable' ? picks | ordinary_ids : picks - ordinary_ids
        if updated != picks
          current_user.settings[::Wxw::EmojiPack::PICKS_KEY] = ::Wxw::EmojiPack.dump_ids(::Wxw::EmojiPack.management_packs(current_user).map(&:id) & updated)
          current_user.settings_will_change!
          current_user.save!
        end
      end
    end
    redirect_to settings_preferences_emoji_favorites_path, notice: t('generic.changes_saved_msg')
  end

  # Choosing a destination is read-only, so search can link here with a GET form.
  def choose
    @operation = params[:remove] ? 'remove' : 'add'
    @emoji_ids = submitted_ids(:emoji_ids)
    @native = Array(params[:native]).grep(String)
    return redirect_to search_settings_preferences_emoji_packs_path, alert: t('wxw_emoji.favorites.no_selection') if @operation == 'remove' && @emoji_ids.empty? && @native.empty?

    load_destinations
    @shortcodes = params[:shortcodes].to_s
  end

  def apply
    @operation = params[:operation].to_s
    raise ActionController::BadRequest unless %w(add remove).include?(@operation)

    @emoji_ids = submitted_ids(:emoji_ids)
    @native = Array(params[:native]).grep(String)
    @shortcodes = params[:shortcodes].to_s
    @pack = favorite_scope.find(params[:target_pack_id])
    load_destinations
    if @emoji_ids.empty? && @shortcodes.blank? && @native.empty?
      render_selection_error(t('wxw_emoji.favorites.no_selection'))
      return render :choose, status: 422
    end

    current_user.with_lock do
      @pack.with_lock do
        members, invalid = Wxw::EmojiMembers.parse([@shortcodes, *@native].join(' '), selected_ids: @emoji_ids, scope: @operation == 'add' ? CustomEmoji.listed : CustomEmoji.local)
        if invalid.any? || members.empty?
          render_selection_error(invalid.empty? ? t('wxw_emoji.favorites.no_selection') : t('wxw_emoji.favorites.invalid_shortcodes', shortcodes: invalid.join(', ')))
          return render :choose, status: 422
        end

        if !@pack.reaction? && members.any?(String)
          render_selection_error(t('wxw_emoji.favorites.native_tray_only'))
          return render :choose, status: 422
        end

        if @pack.reaction?
          if @operation == 'add'
            @pack.add_tray_members!(members)
          else
            custom, native = members.partition { |member| member.is_a?(Integer) }
            rows = @pack.tray_members
            rows.where(custom_emoji_id: custom).or(rows.where(name: native)).delete_all
          end
        elsif @operation == 'add'
          members.each do |member|
            favorite = ::Wxw::EmojiFavorite.find_or_initialize_by(user: current_user, custom_emoji_id: member)
            favorite.update!(pack: @pack, position: nil) if favorite.pack_id != @pack.id
          end
        else
          @pack.favorites.where(custom_emoji_id: members).destroy_all
        end
        @pack.touch
      end
    end
    redirect_to search_settings_preferences_emoji_packs_path(pack_id: @pack.id), notice: t('generic.changes_saved_msg')
  end

  private

  def favorite_scope
    ::Wxw::EmojiPack.where(user_id: current_user.id)
  end

  def set_pack
    @pack = favorite_scope.find(params[:id])
  end

  def ordered_favorites
    ::Wxw::EmojiPack.management_packs(current_user).select(&:personal?)
  end

  def load_destinations
    @packs = ordered_favorites
    @target_pack_id = params[:target_pack_id].to_s
  end

  def resource_params
    params.expect(wxw_emoji_pack: [:name, :featured_shortcode])
  end

  def submitted_ids(key)
    raw = params[key] || []
    raise ActionController::BadRequest unless raw.is_a?(Array) && raw.all?(String)

    ids = raw.reject(&:empty?).map { |value| Integer(value, exception: false) }
    raise ActionController::BadRequest unless ids.all? { |id| id&.positive? && id <= 9_223_372_036_854_775_807 } && ids.uniq.size == ids.size

    ids
  end

  def render_selection_error(message)
    @selection_error = message
    nil
  end
end
