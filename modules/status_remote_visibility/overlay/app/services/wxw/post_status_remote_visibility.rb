# frozen_string_literal: true

module Wxw::PostStatusRemoteVisibility
  private

  def wxw_preprocess_remote_visibility!
    @wxw_remote_visibility = @options.fetch(:wxw_remote_visibility) do
      default = @account.user&.wxw_default_remote_privacy if @options[:visibility].nil?
      WxwStatusSetting.normalize_remote_visibility(default, @in_reply_to&.proper&.wxw_remote_visibility) || default
    end

    @wxw_remote_visibility = @wxw_remote_visibility.to_s unless @wxw_remote_visibility.nil?
    @wxw_remote_visibility = :unlisted if @wxw_remote_visibility&.to_sym == :public && @account.silenced?
    @wxw_remote_visibility = WxwStatusSetting.normalize_remote_visibility(@visibility, @wxw_remote_visibility)
  end

  def wxw_snapshot_remote_visibility!(options_hash)
    options_hash[:visibility] = @visibility
    options_hash[:wxw_remote_visibility] = @wxw_remote_visibility
  end

  def wxw_quote_requires_mention?(status)
    return false if @quoted_status.nil? || @quoted_status.account_id == @account.id

    status.direct_visibility? || (status.wxw_effective_remote_visibility == 'direct' && @quoted_status.account.remote?)
  end
end
