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
    emoji = Fabricate(:custom_emoji, shortcode: 'cat', visible_in_picker: false)
    quiet = Fabricate(:custom_emoji, shortcode: 'quiet', disabled: true)
    remote = Fabricate(:custom_emoji, shortcode: 'cat', domain: 'peer.test')
    public_post = Fabricate(:status)
    public_id = public_post.id
    restricted_id = Fabricate(:status, visibility: :private).id
    target = ActivityPub::TagManager.instance.uri_for(public_post)
    3.times do
      peer = Fabricate(:remote_account, domain: remote.domain)
      Wxw::StatusReactionService.new.receive(peer, public_post, "#{peer.uri}/likes/1", ':cat:', [], target_uri: target)
    end
    Wxw::StatusReactionCount.insert_all!([
      { status_id: public_id, name: '❤️', count: 6 },
      { status_id: public_id, name: ':cat:', count: 2 },
      { status_id: public_id, name: ':quiet:', count: 1 },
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
    described_class.notify(public_id, nil, [['❤️', 1, 5, stamp + 1, nil], ['🍮', -1, 0, stamp, nil], [':quiet:', 1, 1, stamp, quiet.id]])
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
      { 'name' => 'cat@peer.test', 'count' => 3, 'url' => be_present, 'static_url' => be_present, 'bytes' => remote.image_file_size, 'reactable' => true },
      { 'name' => 'quiet', 'count' => 1, 'reactable' => false },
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

  it 'refreshes matching sources together when a local emoji is disabled and a voter withdraws' do
    local = Fabricate(:custom_emoji, shortcode: 'review_cat')
    peer = Fabricate(:remote_account)
    remote = Fabricate(:custom_emoji, shortcode: local.shortcode, domain: peer.domain)
    post = Fabricate(:status)
    service = Wxw::StatusReactionService.new
    key = Wxw::StatusReaction.key(local)
    remote_key = Wxw::StatusReaction.key(remote)
    first, second = Array.new(2) { Fabricate(:user).account }
    service.set(first, post, key)
    service.set(second, post, key)
    service.set(Fabricate(:user).account, post, '👍')
    service.receive(peer, post, "#{peer.uri}/likes/1", key, [], target_uri: ActivityPub::TagManager.instance.uri_for(post))
    expect(Wxw::StatusReaction.merged_keys(post, key)).to contain_exactly(key, remote_key)

    local.update!(disabled: true)
    service.remove(first, post)
    expect(Wxw::StatusReaction.merged_keys(post, key)).to eq([key])
    bucket = RedisConnection.with(&:time).first.to_i / described_class::INTERVAL - 1
    redis_key = "#{described_class::COUNT_PREFIX}#{bucket}"
    stamp = (bucket * described_class::INTERVAL * 1_000_000).to_s
    RedisConnection.with { |redis| redis.hset(redis_key, "#{post.id}:#{local.shortcode}", [1, stamp, local.id.to_s].to_json) }
    expect(described_class).to receive(:script).with(anything, described_class::PUBLISH, described_class::PUBLISH_SHA, anything) do |_, _, _, args|
      frame = JSON.parse(args.last).sole.second
      expect(frame.fetch('reactions').map(&:first)).to contain_exactly(
        { 'name' => local.shortcode, 'count' => 1, 'reactable' => false },
        { 'name' => Wxw::StatusReaction.public_name(remote_key), 'count' => 1, 'url' => be_present, 'static_url' => be_present, 'bytes' => remote.image_file_size }
      )
    end
    described_class.new.perform(bucket)
  ensure
    RedisConnection.with { |redis| redis.hdel(redis_key, "#{post.id}:#{local.shortcode}") } if redis_key
  end

  it 'publishes the image from the vote source when another account domain uses the same shortcode' do
    peer = Fabricate(:account, domain: 'home.test', protocol: :activitypub, uri: 'https://home.test/users/cat')
    uri = 'https://home.test/emojis/cat'
    image = Fabricate(:custom_emoji, shortcode: 'cat', domain: peer.domain, uri: uri, image: attachment_fixture('emojo.png'))
    post = Fabricate(:status)
    Wxw::StatusReactionService.new.receive(peer, post, "#{peer.uri}/likes/1", ':cat:', [], target_uri: ActivityPub::TagManager.instance.uri_for(post))
    vote = post.favourites.sole.wxw_status_reaction
    other = Fabricate(:account, domain: 'archive.test', protocol: :activitypub, uri: 'https://home.test/archive/cat')
    Fabricate(:custom_emoji, shortcode: 'cat', domain: other.domain, uri: uri, image: attachment_fixture('mini-static.gif'))

    name = Wxw::StatusReaction.public_name(vote.name)
    bucket = RedisConnection.with(&:time).first.to_i / described_class::INTERVAL - 1
    redis_key = "#{described_class::COUNT_PREFIX}#{bucket}"
    field = "#{post.id}:#{name}"
    stamp = (bucket * described_class::INTERVAL * 1_000_000).to_s
    RedisConnection.with { |redis| redis.hset(redis_key, field, [1, stamp, image.id.to_s].to_json) }
    expect(described_class).to receive(:script).with(anything, described_class::PUBLISH, described_class::PUBLISH_SHA, anything) do |_, _, _, args|
      row = JSON.parse(args.last).sole.second.fetch('reactions').sole.first
      expect(row).to include('name' => name, 'count' => 1, 'bytes' => image.image_file_size, 'url' => end_with(image.image.url))
    end
    described_class.new.perform(bucket)
  ensure
    RedisConnection.with { |redis| redis.hdel(redis_key, field) } if redis_key
  end

  it 'refreshes the other sources of a reuploaded local shortcode on the next vote change' do
    local = Fabricate(:custom_emoji, shortcode: 'review_cat', image: attachment_fixture('mini-static.gif'))
    peer = Fabricate(:remote_account)
    remote = Fabricate(:custom_emoji, shortcode: local.shortcode, domain: peer.domain, image: attachment_fixture('mini-static.gif'))
    post = Fabricate(:status)
    service = Wxw::StatusReactionService.new
    first, second = Array.new(2) { Fabricate(:user).account }
    key, source = [local, remote].map { |emoji| Wxw::StatusReaction.key(emoji) }
    service.set(first, post, key)
    service.set(second, post, key)
    service.set(Fabricate(:user).account, post, '👍')
    service.receive(peer, post, "#{peer.uri}/likes/1", key, [], target_uri: ActivityPub::TagManager.instance.uri_for(post))
    expect(Wxw::StatusReaction.merged_keys(post, key)).to contain_exactly(key, source)
    local.destroy!
    replacement = Fabricate(:custom_emoji, shortcode: local.shortcode, image: attachment_fixture('emojo.png'))
    expect(replacement.image_file_size).not_to eq(remote.image_file_size)
    service.remove(first, post)

    # The old vote follows the current image even after its cache row was replaced.
    rows = Wxw::StatusReactionCount.for_broadcast(post.id.to_s => [[local.shortcode, '99']])
    images = Wxw::StatusReaction.assets_for(rows.pluck(2))
    expect(rows.map { |r| r.values_at(2, 3) }).to contain_exactly([local.shortcode, 1], [Wxw::StatusReaction.public_name(source), 1])
    expect(images.values.pluck(:bytes)).to contain_exactly(replacement.image_file_size, remote.image_file_size)
    expect(images.values).not_to include(have_key(:reactable))
    expect(Wxw::StatusReaction.merged_keys(post, key)).to eq([key])
  end
end
