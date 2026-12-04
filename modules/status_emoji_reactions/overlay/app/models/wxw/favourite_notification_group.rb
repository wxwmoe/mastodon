# frozen_string_literal: true

class Wxw::FavouriteNotificationGroup
  def self.for(account, key, max_id: nil)
    # Background cleanup may still have notifications from a muted account or blocked domain.
    hidden_domains = Account.where(domain: account.domain_blocks.select(:domain))
    notifications = account.notifications.without_suspended.by_group_key(key)
    notifications = notifications.where(id: ...max_id.to_i) if max_id.present?
    sample = notifications
                    .where.not(from_account_id: account.block_relationships.select(:target_account_id))
                    .where.not(from_account_id: account.mute_relationships.where(hide_notifications: true).select(:target_account_id))
                    .where.not(from_account_id: hidden_domains.select(:id))
                    .select('notifications.*', 'COUNT(*) OVER () AS group_count', 'MIN(notifications.id) OVER () AS group_min_id')
                    .reorder(id: :desc).limit(NotificationGroup::SAMPLE_ACCOUNTS_SIZE).preload(:from_account).to_a

    latest = sample.first || raise(ActiveRecord::RecordNotFound)
    NotificationGroup.new(notification: latest, group_key: key, most_recent_notification_id: latest.id,
                          notifications_count: latest.group_count, sample_accounts: sample.map(&:from_account),
                          pagination_data: { min_id: latest.group_min_id, latest_notification_at: latest.created_at })
  end
end
