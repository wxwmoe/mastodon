# frozen_string_literal: true

require 'timeout'

class Wxw::ReactionDeliveryWorker
  include Sidekiq::Worker
  sidekiq_options queue: 'push', retry: Wxw::ReactionDelivery::MAX_ATTEMPTS - 1, dead: false

  def perform(key, legacy_inbox = nil)
    if legacy_inbox
      keys = Wxw::ReactionDelivery.where(account_id: key, inbox: legacy_inbox).distinct.pluck(:ordering_key)
      return Wxw::ReactionDelivery.wake_after_commit(keys)
    end

    while (message = Wxw::ReactionDelivery.claim(key))
      claim = Wxw::ReactionDelivery.where(id: message.id, attempts: message.attempts)
      # Bound the whole attempt as well as Mastodon's individual network operations.
      timeout = message.available_at - Time.current - 30.seconds
      break unless timeout.positive?

      begin
        Timeout.timeout(timeout, HTTP::TimeoutError) do
          ActivityPub::DeliveryWorker.new.perform(message.payload.to_json, message.account_id, message.inbox)
        end
      rescue StandardError
        unless message.attempts_exhausted?
          # Other wakeups for this post must also respect the retry delay.
          delay = ((message.attempts - 1)**4) + 15
          claim.update_all(available_at: delay.seconds.from_now)
          raise
        end
      end

      break if claim.delete_all.zero?
    end
  end
end
