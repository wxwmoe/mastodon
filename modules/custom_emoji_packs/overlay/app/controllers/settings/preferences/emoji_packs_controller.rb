# frozen_string_literal: true

class Settings::Preferences::EmojiPacksController < Settings::Preferences::BaseController
  before_action :set_packs, only: :index

  def index
    return render :bulk_sort, locals: { favorites: false } if params[:sort] == '1'

    @packs = @pagination = Kaminari.paginate_array(@packs).page(params[:page]).per(CustomEmoji.default_per_page)
  end

  def search
    @packs = ::Wxw::EmojiPack.management_packs(current_user)
    @selected_pack_id = params[:pack_id].to_s
    pack_id = Integer(@selected_pack_id, exception: false)
    @reset_params = { pack_id: @selected_pack_id }
    @shortcode = params[:shortcode].to_s.strip
    @emojis = CustomEmoji.listed
    if pack_id == 0
      selected = ::Wxw::EmojiPack.selection_for(current_user)
      category_ids = selected.select(&:site?).map(&:custom_emoji_category_id)
      favorite_ids = ::Wxw::EmojiFavorite.where(pack_id: selected.select(&:favorite?).map(&:id)).select(:custom_emoji_id)
      @emojis = @emojis.where(category_id: category_ids).or(@emojis.where(id: favorite_ids))
    elsif @selected_pack_id.present?
      @pack = @packs.find { |pack| pack.id == pack_id }
      return load_collection if @pack&.personal?

      @emojis = @pack ? @emojis.where(category_id: @pack.custom_emoji_category_id) : @emojis.none
    end
    @emojis = @emojis.merge(CustomEmoji.search(@shortcode)) if @shortcode.present?
    category_order = @packs.filter_map(&:custom_emoji_category_id)
    @emojis = @emojis.in_order_of(:category_id, category_order, filter: false) if @pack.nil? && category_order.any?
    @members = @pagination = @emojis.order(:shortcode, :id).page(params[:page])
  end

  def update
    saved = current_user.with_lock do
      set_packs
      return render_invalid_submission unless valid_submission?

      case action_from_button
      when 'reset'
        current_user.settings[::Wxw::EmojiPack::PICKS_KEY] = nil
        current_user.settings[::Wxw::EmojiPack::ORDER_KEY] = nil
      when 'save_order'
        current_user.settings[::Wxw::EmojiPack::ORDER_KEY] = ::Wxw::EmojiPack.dump_ids(order_with_unlisted_packs(@submitted_order))
      end
      current_user.settings_will_change!
      current_user.update(user_params)
    end
    if saved
      I18n.locale = current_user.locale
      redirect_to after_update_redirect_path, notice: I18n.t('generic.changes_saved_msg')
    else
      render :index, status: 422
    end
  end

  private

  def load_collection
    results = collection_results
    @sorting = params[:sort] == '1' && @shortcode.blank?
    unless @sorting
      results = @pagination = results.page(params[:page]).per(CustomEmoji.default_per_page)
      @sort_all = @shortcode.blank? && @pagination.total_pages > 1
    end
    @members = @pack.collection_members(results)
  end

  def collection_results
    rows = @pack.collection_rows
    return rows if @shortcode.blank?

    if @pack.reaction?
      natives = @pack.tray_members.where.not(name: nil).pluck(:name).select { |glyph| native_match?(glyph) }
      return rows.where(name: natives).or(rows.where(custom_emoji_id: CustomEmoji.search(@shortcode).select(:id)))
    end

    rows.merge(CustomEmoji.search(@shortcode))
  end

  def native_match?(glyph)
    glyph == Wxw::EmojiMembers.unicode(@shortcode) || Wxw::EmojiMembers.english_name(glyph).downcase.include?(@shortcode.downcase)
  end

  def set_packs
    @full_order = ::Wxw::EmojiPack.management_packs(current_user).reject(&:reaction?)
    @default_picks = @full_order.filter_map { |pack| pack.id if pack.favorite? || pack.default_enabled? }
    @saved_picks = ::Wxw::EmojiPack.picked_ids(current_user)
    picked_ids = @saved_picks || @default_picks
    @numbered = ::Wxw::EmojiPack.numbered?(current_user)
    picked_lookup = picked_ids.index_with(true)
    @packs = @full_order.reject { |pack| pack.favorite? && !picked_lookup.key?(pack.id) }
    @management_order = @packs.map(&:id)
    @pack_icons = ::Wxw::EmojiPack.icon_emojis_for(@packs)
    picked_packs = @packs.select { |pack| picked_lookup.key?(pack.id) }
    @picked_ids = picked_packs.map(&:id)
    @picked_lookup = @picked_ids.index_with(true)
    picker_packs = @numbered ? ::Wxw::EmojiPack.picker_packs(picked_packs) : []
    @picker_positions = picker_packs.map(&:id).each_with_index.to_h
    @number_width = [picker_packs.size, 1].max.to_s.length
  end

  def after_update_redirect_path
    params[:sort_scope] == 'favorites' ? settings_preferences_emoji_favorites_path : settings_preferences_emoji_packs_path
  end

  def user_params
    settings = emoji_settings
    settings.empty? ? {} : { settings_attributes: settings }
  end

  def emoji_settings
    return {} if action_from_button == 'reset'
    return { ::Wxw::EmojiPack::NUMBERED_KEY => numbered_after_button ? '1' : '0' } if action_from_button == 'numbered'
    return {} if action_from_button == 'save_order'

    picks = picks_after_action
    return {} if picks.nil?

    settings = {}
    settings[::Wxw::EmojiPack::PICKS_KEY] = ::Wxw::EmojiPack.dump_ids(picks)
    settings[::Wxw::EmojiPack::NUMBERED_KEY] = numbered_after_button ? '1' : '0'
    settings
  end

  def submitted_ids
    raw = params.dig(:user, :emoji_ids)
    return nil unless raw.is_a?(Array) && raw.all?(String)

    ids = raw.reject(&:empty?).map { |id| Integer(id, exception: false) }
    return nil unless ids.all? { |id| id&.positive? }

    ids.uniq
  end

  def submitted_order_ids
    raw = params.key?(:pack_order) ? JSON.parse(params.expect(:pack_order)) : params.dig(:user, :emoji_order)
    return unless raw.is_a?(Array) && raw.all?(String)

    ids = raw.map { |id| Integer(id, exception: false) }
    expected = params[:sort_scope] == 'favorites' ? @full_order.select(&:favorite?).map(&:id) : @management_order
    return unless ids.size == expected.size && ids.to_set == expected.to_set

    ids
  rescue JSON::ParserError
    nil
  end

  def order_with_unlisted_packs(order)
    visible = order.to_set
    reordered = order.each
    @full_order.map { |pack| visible.include?(pack.id) ? reordered.next : pack.id }
  end

  def action_from_button
    return 'enable' if params[:enable]
    return 'disable' if params[:disable]
    return 'numbered' if params[:numbered]
    return 'reset' if params[:reset]
    return 'save_order' if params[:save_order]

    nil
  end

  def numbered_after_button
    action_from_button == 'numbered' ? !@numbered : @numbered
  end

  def picks_after_action
    return @saved_picks if %w(numbered save_order).include?(action_from_button)
    return nil if action_from_button == 'reset'
    return @picks_after_action if defined?(@picks_after_action)

    ids = submitted_ids
    @picks_after_action = unless ids.nil?
                            picks = case action_from_button
                                    when 'enable'  then @picked_ids | ids
                                    when 'disable' then @picked_ids - ids
                                    else @picked_ids
                                    end
                            normalize(picks)
                          end
  end

  def normalize(ids)
    selected = ids.index_with(true)
    @packs.filter_map { |pack| pack.id if selected.key?(pack.id) }
  end

  def valid_submission?
    case action_from_button
    when 'enable', 'disable'
      !submitted_ids.nil? && (submitted_ids - @management_order).empty?
    when 'save_order'
      @submitted_order = submitted_order_ids
    when 'numbered', 'reset'
      true
    else
      false
    end
  end

  def render_invalid_submission
    current_user.errors.add(:base, :invalid)
    render :index, status: 422
  end
end
