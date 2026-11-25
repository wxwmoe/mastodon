# frozen_string_literal: true

class Wxw::ReactionRecoveryScheduler
  include Sidekiq::Worker

  sidekiq_options queue: 'scheduler', retry: false, lock: :until_executed

  def perform
    due = Wxw::StatusReaction.where(retry_at: ..Time.current).order(:retry_at, :id).limit(500)
    due.pluck(:pending_status_uri).uniq.each { |uri| Wxw::ReactionRecoveryWorker.perform_async(uri) }
  end
end
