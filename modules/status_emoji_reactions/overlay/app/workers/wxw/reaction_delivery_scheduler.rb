# frozen_string_literal: true

class Wxw::ReactionDeliveryScheduler
  include Sidekiq::Worker

  sidekiq_options queue: 'scheduler', retry: false, lock: :until_executed

  def perform
    Wxw::ReactionDelivery.wake_after_commit(Wxw::ReactionDelivery.overdue_keys)
    Wxw::StatusReaction.prune_expired
  end
end
