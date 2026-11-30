# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::ReactionBroadcastWorker do
  it 'reads the committed owner and affected counts together, including zero and a newer choice' do
    actor = Fabricate(:user).account
    other = Fabricate(:user).account
    post = Fabricate(:status)
    service = Wxw::StatusReactionService.new
    emoji = Fabricate(:custom_emoji, shortcode: 'cat')
    service.set(other, post, '👍')
    service.set(actor, post, ':cat:')
    receipt = ->(*names) { described_class.personal_confirmation(post.id, actor.id, names.map { |name| [name] }) }
    first = receipt.call(':cat:')
    expect(first).to match(status_id: post.id.to_s, name: 'cat', seq: /\A\d+\z/, reactions: [{ name: 'cat', count: 1, url: be_present, static_url: be_present, bytes: emoji.image_file_size }])
    emoji.update_column(:image_file_size, nil)
    expect(receipt.call(':cat:').fetch(:reactions).sole).to match(name: 'cat', count: 1, url: be_present, static_url: be_present)
    service.set(actor, post, '👍')
    # A delayed callback for cat also observes the later switch in this snapshot.
    changed = receipt.call(':cat:')
    expect(changed[:name]).to eq('👍')
    expect(changed[:reactions]).to contain_exactly({ name: 'cat', count: 0 }, { name: '👍', count: 2 })
    service.remove(actor, post)
    expect(receipt.call('👍')).to match(status_id: post.id.to_s, seq: /\A\d+\z/, reactions: [{ name: '👍', count: 1 }])
    expect(receipt.call).to match(status_id: post.id.to_s, seq: /\A\d+\z/, reactions: [])
    service.set(actor, post)
    expect(receipt.call).to match(status_id: post.id.to_s, seq: /\A\d+\z/, reactions: [], legacy_favourite: true)
    service.set(actor, post, '❤️')
    expect(receipt.call('❤️')).to match(status_id: post.id.to_s, name: '❤️', seq: /\A\d+\z/, reactions: [{ name: '❤️', count: 1 }])
    service.remove(actor, post)
    expect(receipt.call('❤️')).to match(status_id: post.id.to_s, seq: /\A\d+\z/, reactions: [{ name: '❤️', count: 0 }])
  end

  it 'schedules one job at the ten-second boundary and sends the latest counts with one entry per post' do
    emoji = Fabricate(:custom_emoji, shortcode: 'cat')
    remote = Fabricate(:custom_emoji, shortcode: 'cat', domain: 'peer.test')
    public_id = Fabricate(:status).id
    restricted_id = Fabricate(:status, visibility: :private).id
    Wxw::StatusReactionCount.insert_all!([
      { status_id: public_id, name: '❤️', count: 6 },
      { status_id: public_id, name: ':cat:', count: 2 },
      { status_id: public_id, name: ':cat@peer.test:', count: 3 },
      { status_id: public_id, name: '🎉', count: 2 },
      { status_id: restricted_id, name: '👍', count: 3 },
    ])
    channel = described_class::CHANNEL
    subscriber = Redis.new(url: ENV.fetch('REDIS_URL', 'redis://localhost:6379'))
    ready = Queue.new
    messages = Queue.new
    thread = Thread.new do
      subscriber.subscribe(channel) do |on|
        on.subscribe { ready << true }
        on.message { |_, data| messages << JSON.parse(data) }
      end
    end
    Timeout.timeout(5) { ready.pop }
    schedules = []
    allow(described_class).to receive(:perform_at) { |at, bucket| schedules << [at, bucket] }
    now = RedisConnection.with(&:time).first.to_i
    sleep(1.1) if (now % 10) == 9
    now = RedisConnection.with(&:time).first.to_i
    stamp = now * 1_000_000
    described_class.notify(public_id, nil, [['❤️', 1, 6, stamp + 2, nil], [':cat:', 1, 2, stamp, emoji.id], [':cat@peer.test:', 1, 3, stamp, remote.id]])
    described_class.notify(public_id, nil, [['❤️', 1, 5, stamp + 1, nil], ['🍮', -1, 0, stamp, nil]])
    described_class.notify(restricted_id, nil, [['👍', 1, 3, stamp, nil]])
    at, bucket = schedules.sole
    expect(at.to_i).to eq((bucket + 1) * 10)
    sleep([at.to_f - Time.now.to_f + 0.1, 0].max)
    described_class.new.perform(bucket)
    posts = Timeout.timeout(5) { messages.pop }.index_by(&:first)
    expect(posts.fetch(public_id.to_s).size).to eq(2)
    order = posts.fetch(public_id.to_s).second.fetch('seq')
    expect(order).to match(/\A\d+\z/)
    expect(posts.fetch(public_id.to_s).second.fetch('reactions')).to contain_exactly(
      { 'name' => '❤️', 'count' => 6 }, { 'name' => 'cat', 'count' => 2, 'url' => be_present, 'static_url' => be_present, 'bytes' => emoji.image_file_size },
      { 'name' => 'cat@peer.test', 'count' => 3, 'url' => be_present, 'static_url' => be_present, 'bytes' => remote.image_file_size, 'match' => true },
      { 'name' => '🍮', 'count' => 0 }
    )
    expect(posts.fetch(restricted_id.to_s)).to eq([restricted_id.to_s, { 'reactions' => [{ 'name' => '👍', 'count' => 3 }], 'seq' => order }, 1])

    # A late worker and a late callback must not roll back the same name.
    prior = bucket - 1
    prefix = described_class::COUNT_PREFIX
    RedisConnection.with do |redis|
      redis.hset("#{prefix}#{prior}", "#{public_id}:❤️", [4, ((prior * 10 + 2) * 1_000_000).to_s, ''].to_json)
      redis.hset("#{prefix}#{prior}", "#{public_id}:🎉", [2, ((prior * 10 + 2) * 1_000_000).to_s, ''].to_json)
    end
    described_class.new.perform(prior)
    late = Timeout.timeout(5) { messages.pop }.sole.second
    expect(late).to match('reactions' => [{ 'name' => '🎉', 'count' => 2 }], 'seq' => be_present)
    future = bucket + 1
    RedisConnection.with { |redis| redis.hset("#{prefix}#{future}", "#{public_id}:❤️", [4, (stamp - 1).to_s, ''].to_json) }
    rows = [[public_id.to_s, { seq: order, reactions: [[{ name: '❤️', count: 4 }, (stamp - 1).to_s], [{ name: '👍', count: 1 }, stamp.to_s]] }]]
    RedisConnection.with { |redis| described_class.script(redis, described_class::PUBLISH, described_class::PUBLISH_SHA, [channel, future, 10, 600, rows.to_json]) }
    expect(Timeout.timeout(5) { messages.pop }.sole.second).to eq('reactions' => [{ 'name' => '👍', 'count' => 1 }], 'seq' => order)
  ensure
    subscriber&.unsubscribe if thread&.alive?
    thread&.join(3)
    subscriber&.close
    RedisConnection.with { |redis| redis.del(*[prior, bucket, future].compact.map { |b| "#{prefix}#{b}" }) } if bucket && prefix
  end
end
