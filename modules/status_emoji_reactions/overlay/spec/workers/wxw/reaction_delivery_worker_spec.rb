# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::ReactionDeliveryWorker, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:inbox) { 'https://receiver.example/inbox' }
  let(:other_inbox) { 'https://other.example/inbox' }
  let(:target) { 'https://origin.example/notes/1' }
  let(:first_like) { like('a', target) }
  let(:next_like) { like('b', target) }
  let(:delivery) { instance_double(ActivityPub::DeliveryWorker) }

  before { allow(ActivityPub::DeliveryWorker).to receive(:new).and_return(delivery) }
  after { account.destroy! }

  def like(id, original)
    { 'type' => 'Like', 'id' => "https://sender.example/likes/#{id}", 'object' => original }
  end

  def undo(activity)
    { 'type' => 'Undo', 'id' => "#{activity.fetch('id')}/undo", 'object' => activity }
  end

  def enqueue(payload, inboxes = [inbox])
    account.with_lock { Wxw::ReactionDelivery.enqueue(account.id, inboxes, payload) }
  end

  it 'coalesces per inbox and lets independent posts and recipients send while a Like is in flight' do
    first_key, other_key = enqueue(first_like, [inbox, other_inbox])
    started = Queue.new
    resume = Queue.new
    delivered = []
    allow(delivery).to receive(:perform) do |json, actor, destination|
      expect(actor).to eq(account.id)
      expect(ActiveRecord::Base.connection_pool.active_connection&.transaction_open?).to be_falsey
      id = JSON.parse(json).fetch('id')
      if id == first_like.fetch('id') && destination == inbox
        started << true
        raise 'test delivery timed out' unless resume.pop(timeout: 10)
      end
      delivered << [destination, id]
    end

    sender = Thread.new { described_class.new.perform(first_key) }
    begin
      expect(started.pop(timeout: 10)).to be true
      expect(enqueue(undo(first_like), [inbox, other_inbox])).to eq([first_key])
      expect(enqueue(next_like, [inbox, other_inbox])).to eq([first_key, other_key])
      different_post = like('c', "#{target}/another")
      different_key = enqueue(different_post).sole
      described_class.new.perform(first_key)
      described_class.new.perform(other_key)
      described_class.new.perform(different_key)
      expect(delivered).to eq([[other_inbox, next_like['id']], [inbox, different_post['id']]])
    ensure
      resume << true
      sender.value
    end
    expect(delivered.last(3)).to eq([first_like['id'], undo(first_like)['id'], next_like['id']].map { |id| [inbox, id] })
    expect(Wxw::ReactionDelivery.where(account: account)).to be_empty
  end

  it 'keeps ambiguous attempts and delays the whole group until the same activity can be retried' do
    key = enqueue(first_like).sole
    allow(delivery).to receive(:perform).and_raise(HTTP::TimeoutError)
    expect { described_class.new.perform(key) }.to raise_error(HTTP::TimeoutError)
    expect(enqueue(undo(first_like))).to eq([key])
    enqueue(next_like)
    received = []
    allow(delivery).to receive(:perform) { |json, *| received << JSON.parse(json).fetch('id') }
    described_class.new.perform(key)
    expect(received).to be_empty
    travel 1.minute do
      described_class.new.perform(key)
      expect(received).to eq([first_like['id'], undo(first_like)['id'], next_like['id']])
    end
  end

  it 'discards just the failed delivery on its seventeenth attempt and continues in order' do
    key, other_key = enqueue(first_like, [inbox, other_inbox])
    head = Wxw::ReactionDelivery.find_by!(ordering_key: key)
    enqueue(next_like)
    sent = []
    allow(delivery).to receive(:perform) do |json, *|
      sent << JSON.parse(json).fetch('id')
      raise HTTP::TimeoutError if sent.last == first_like.fetch('id')
    end

    16.times do |i|
      travel_to(head.reload.available_at + 1.second) do
        expect { described_class.new.perform(key) }.to raise_error(HTTP::TimeoutError)
        expect(head.reload.attempts).to eq(i + 1)
      end
    end
    travel_to(head.available_at + 1.second) { described_class.new.perform(key) }

    expect(sent).to eq(([first_like.fetch('id')] * 17) + [next_like.fetch('id')])
    expect(Wxw::ReactionDelivery.where(ordering_key: key)).to be_empty
    expect(Wxw::ReactionDelivery.find_by!(ordering_key: other_key).attempts).to eq(0)
  end

  it 'keeps the final lease until it expires, then wakes the queue and skips the exhausted head' do
    key = enqueue(first_like).sole
    Wxw::ReactionDelivery.find_by!(ordering_key: key).update!(attempts: 16)
    last_claim = Wxw::ReactionDelivery.claim(key)
    expect(last_claim.attempts).to eq(17)
    enqueue(undo(first_like))
    enqueue(next_like)
    sent = []
    allow(delivery).to receive(:perform) { |json, *| sent << JSON.parse(json).fetch('id') }

    travel_to(last_claim.available_at - 1.second) do
      described_class.new.perform(key)
      expect(Wxw::ReactionDelivery.overdue_keys).not_to include(key)
      expect(last_claim.reload.attempts).to eq(17)
      expect(sent).to be_empty
    end
    travel_to(last_claim.available_at + 1.second) do
      expect { Wxw::ReactionDeliveryScheduler.new.perform }.to change(described_class.jobs, :size).by(1)
      described_class.new.perform(*described_class.jobs.last.fetch('args'))
    end
    expect(sent).to eq([undo(first_like).fetch('id'), next_like.fetch('id')])
    expect(Wxw::ReactionDelivery.where(ordering_key: key)).to be_empty
  end

  it 'recovers lost wakeups and expired claims, and fences stale acknowledgements' do
    key = enqueue(first_like).sole
    unwoken = enqueue(first_like, [other_inbox]).sole
    old = Wxw::ReactionDelivery.claim(key)
    enqueue(undo(first_like))
    expect(Wxw::ReactionDelivery.claim(key)).to be_nil
    travel 11.minutes do
      expect { Wxw::ReactionDeliveryScheduler.new.perform }.to change(described_class.jobs, :size).by(2)
      expect(described_class.jobs.last(2).pluck('args')).to contain_exactly([key], [unwoken])
      current = Wxw::ReactionDelivery.claim(key)
      expect(current.id).to eq(old.id)
      expect(Wxw::ReactionDelivery.where(id: old.id, attempts: old.attempts).delete_all).to eq(0)
      expect(Wxw::ReactionDelivery.claim(key)).to be_nil
    end
  end

  it 'bulk-wakes unique groups only after the outer transaction commits' do
    inboxes = (1..501).map { |i| "https://site#{i}.example/inbox" }
    keys = nil
    expect(described_class).to receive(:push_bulk).once.and_call_original
    Wxw::ReactionDelivery.transaction do
      keys = enqueue(first_like, inboxes)
      Wxw::ReactionDelivery.wake_after_commit(keys + keys)
      expect(described_class.jobs).to be_empty
    end
    expect(described_class.jobs.pluck('args').flatten).to match_array(keys)
    Wxw::ReactionDelivery.transaction do
      Wxw::ReactionDelivery.wake_after_commit(enqueue(next_like, [other_inbox]))
      raise ActiveRecord::Rollback
    end
    expect(Wxw::ReactionDelivery.where(account: account).count).to eq(501)
  end

  it 'preserves previously queued Likes of unknown delivery state and accepts old worker arguments' do
    legacy = Wxw::ReactionDelivery.create!(account: account, inbox: inbox, payload: first_like).reload
    expect(enqueue(undo(first_like))).to eq([legacy.ordering_key])
    expect { described_class.new.perform(account.id, inbox) }.to change(described_class.jobs, :size).by(1)
    expect(described_class.jobs.last.fetch('args')).to eq([legacy.ordering_key])
    expect(Wxw::ReactionDelivery.where(account: account).order(:id).pluck(:payload)).to eq([first_like, undo(first_like)])
  end

  it 'matches the exact Like and actor even when target and inbox are shared' do
    other = Fabricate(:account)
    ours = enqueue(first_like).sole
    theirs = other.with_lock { Wxw::ReactionDelivery.enqueue(other.id, [inbox], first_like) }.sole
    expect(theirs).not_to eq(ours)
    enqueue(next_like)
    expect(enqueue(undo(first_like))).to be_empty
    expect(Wxw::ReactionDelivery.where(ordering_key: ours).pluck(:payload)).to eq([next_like])
    expect(Wxw::ReactionDelivery.where(ordering_key: theirs).pluck(:payload)).to eq([first_like])
  ensure
    other&.destroy!
  end
end
