# frozen_string_literal: true

class Api::V1::WxwStatusReactionsController < Api::V1::Statuses::BaseController
  skip_before_action :set_status, only: :index
  before_action -> { authorize_if_got_token! :read, :'read:statuses' }, only: [:index, :show]
  before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: :accounts
  before_action -> { doorkeeper_authorize! :write, :'write:favourites' }, only: [:update, :destroy]
  before_action :require_user!, only: [:update, :destroy]

  def index
    ids = request.request_parameters[:_json]
    raise ActionController::ParameterMissing, :ids unless ids.is_a?(Array) && request.raw_post.lstrip.start_with?('[')
    raise Mastodon::ValidationError unless ids.all? { |id| id.is_a?(String) && /\A[1-9]\d{0,18}\z/.match?(id) && id.to_i <= 2**63 - 1 }

    ids = ids.uniq
    raise Mastodon::ValidationError if ids.size > 100
    statuses = Status.where(id: ids).includes(:account, :mentions, reblog: [:account, :mentions])
    authors = statuses.flat_map { |status| [status.account, status.proper.account] }.uniq(&:id)
    current_account.preload_relations!(authors.map(&:id), authors.filter_map(&:domain)) if current_account && authors.any?
    visible = statuses.filter_map do |status|
      next unless StatusPolicy.new(current_account, status).show?
      status.proper unless status.reblog? && !StatusPolicy.new(current_account, status.proper).show?
    end
    summaries = Wxw::StatusReaction.snapshots(visible.map(&:id).uniq, current_account&.id)
    visible.each { |status| Wxw::ReactionReaders.observe(status, current_account&.id) if summaries.key?(status.id) }
    render json: summaries
  end

  def show
    render_summary
  end

  def update
    Wxw::StatusReactionService.new.set(current_account, @status, reaction_key)
    render_empty
  end

  def destroy
    Wxw::StatusReactionService.new.remove(current_account, @status, expected_key: reaction_key)
    render_empty
  end

  def accounts
    original = @status.proper
    accounts = Account.without_suspended
    accounts = accounts.not_excluded_by_account(current_account) if current_account
    keys = params[:merged] == 'true' ? Wxw::StatusReaction.merged_keys(original, reaction_key, bytes: params[:bytes]) : [reaction_key]
    matching = original.favourites.joins(:wxw_status_reaction).where(wxw_status_reactions: { name: keys })
    scope = matching.where(account_id: accounts.select(:id))
    limit = limit_param(DEFAULT_ACCOUNTS_LIMIT).clamp(1, 80)
    association = Account.reflect_on_association(:wxw_account_setting) ? { account: :wxw_account_setting } : :account
    rows = scope.paginate_by_max_id(limit + 1, params[:max_id]).preload(association).to_a
    page = rows.first(limit)
    render json: { accounts: account_previews(page.map(&:account)), next_max_id: (page.last.id.to_s if rows.size > limit) }
  end

  private

  def set_status
    super
    return if performed? || !@status.reblog?

    @status = @status.proper
    authorize @status, :show?
  rescue Mastodon::NotPermittedError
    not_found
  end

  def reaction_key
    name = request.path_parameters.fetch(:name)
    raise Mastodon::ValidationError if name.start_with?(':')

    Wxw::StatusReaction.storage_key(name)
  end

  def account_previews(accounts)
    codes = accounts.to_h { |account| [account, account.display_name.scan(CustomEmoji::DISPLAY_NAME_RE).flatten.uniq] }
    scope = codes.group_by { |account, _| account.domain }.reduce(CustomEmoji.none) do |relation, (domain, entries)|
      names = entries.flat_map(&:last).uniq
      names.empty? ? relation : relation.or(CustomEmoji.where(domain: domain, shortcode: names))
    end
    images = scope.enabled.to_h do |emoji|
      image = REST::CustomEmojiSerializer.new(emoji)
      [[emoji.domain, emoji.shortcode], { shortcode: emoji.shortcode, url: image.url, static_url: image.static_url }]
    end

    codes.map do |account, names|
      profile = REST::AccountSerializer.new(account)
      row = { id: profile.id, acct: profile.acct, display_name: account.display_name, avatar: profile.avatar, avatar_static: profile.avatar_static }
      row[:is_cat] = true if account.respond_to?(:is_cat?) && account.is_cat?
      emojis = names.filter_map { |name| images[[account.domain, name]] }
      row[:emojis] = emojis if emojis.any?
      row
    end
  end

  def render_summary
    id = @status.proper.id
    snapshot = Wxw::StatusReaction.snapshots([id], current_account&.id)[id]
    return not_found unless snapshot

    Wxw::ReactionReaders.observe(@status.proper, current_account&.id)
    render json: snapshot
  end
end
