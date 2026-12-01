# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::StatusReactionService do
  let(:actor) { Fabricate(:account, domain: 'peer.test', protocol: :activitypub, uri: 'https://peer.test/users/cat', inbox_url: 'https://peer.test/inbox') }
  let(:post) { Fabricate(:status, account: Fabricate(:user).account) }
  let(:target) { ActivityPub::TagManager.instance.uri_for(post) }

  def like(id, **fields)
    { 'id' => "#{actor.uri}/likes/#{id}", 'type' => 'Like', 'actor' => actor.uri, 'object' => target }.merge(fields.stringify_keys)
  end

  def deliver_to_inbox(json)
    ActivityPub::ProcessActivityService.new.call(json.reverse_merge('@context' => 'https://www.w3.org/ns/activitystreams').to_json, actor)
  end

  def undo(activity, by_id: false)
    id = activity.fetch('id')
    deliver_to_inbox('id' => "#{id}/undo", 'type' => 'Undo', 'actor' => actor.uri, 'object' => by_id ? id : activity)
  end

  it 'keeps one favourite across Misskey and Pleroma reactions, including replays and out-of-order Undos' do
    a = like(1, content: '😮', _misskey_reaction: '😮')
    b = like(2, type: 'EmojiReact', content: '👍')
    deliver_to_inbox(a)
    expect(post.favourites.sole.wxw_status_reaction.name).to eq('😮')
    deliver_to_inbox(b)
    deliver_to_inbox(b)
    undo(a, by_id: true)
    deliver_to_inbox(a)
    expect(post.reload.favourites_count).to eq(1)
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to eq([{ name: '👍', count: 1 }])
    undo(b, by_id: true)
    expect(post.reload.favourites_count).to eq(0)
    deliver_to_inbox(b)
    expect(post.favourites.reload).to be_empty
    c = like(3, type: 'EmojiReact', content: '🎉')
    undo(c)
    deliver_to_inbox(c)
    expect(post.favourites.reload).to be_empty
  end

  it 'keeps equal shortcodes from different origins separate, and respects media blocks' do
    other = Fabricate(:account, domain: 'another.test', protocol: :activitypub)
    emoji = Fabricate(:custom_emoji, domain: actor.domain, shortcode: 'wide')
    Fabricate(:custom_emoji, domain: other.domain, shortcode: 'wide')
    delivered = like(5, content: ':wide:')
    deliver_to_inbox(delivered)
    ActivityPub::Activity.factory(delivered.merge('id' => "#{other.uri}/likes/6", 'actor' => other.uri), other).perform
    expect(Wxw::StatusReaction.snapshots([post.id]).fetch(post.id).fetch(:reactions).pluck(:name)).to contain_exactly('wide@peer.test', 'wide@another.test')
    expect(post.favourites.find_by!(account: actor).wxw_status_reaction.custom_emoji).to eq(emoji)
    expect { described_class.new.set(post.account, post, ':wide@peer.test:') }.to raise_error(Mastodon::ValidationError)
    Fabricate(:domain_block, domain: 'peer.test', reject_media: true)
    row = Wxw::StatusReaction.snapshots([post.id]).fetch(post.id).fetch(:reactions).find { |r| r[:name] == 'wide@peer.test' }
    expect(row).not_to have_key(:url)
    expect { described_class.new.set(post.account, post, Wxw::StatusReaction.storage_key(row[:name])) }.to raise_error(Mastodon::ValidationError)
  end

  it 'retains a favourite for an unknown shortcode without advertised artwork or a matching cache entry' do
    Fabricate(:custom_emoji, shortcode: 'internal', domain: 'other.test')
    json = like(7, content: ':internal:')
    deliver_to_inbox(json)
    expect(post.favourites.sole.wxw_status_reaction.name).to be_nil
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to be_empty
    expect(post.reload.favourites_count).to eq(1)
    expect(a_request(:get, %r{https://peer\.test/})).not_to have_been_made
    undo(json)
    expect(post.favourites.reload).to be_empty
  end

  it 'tries advertised artwork first and falls back to a plain Like when the download cannot produce an image', :attachment_processing do
    url = 'https://peer.test/emoji/missing.png'
    tag = { 'type' => 'Emoji', 'name' => ':missing:', 'icon' => { 'url' => url } }
    stub_request(:get, url).to_return({ status: 503 }, { body: 'not an image', headers: { 'Content-Type' => 'text/html' } })
    [10, 11].each do |id|
      activity = like(id, content: ':missing:', tag: [tag])
      deliver_to_inbox(activity)
      expect(post.favourites.reload.sole.wxw_status_reaction).to have_attributes(name: nil, activity_uri: activity.fetch('id'))
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to be_empty
      undo(activity)
    end
    expect(a_request(:get, url)).to have_been_made.twice
    expect(CustomEmoji.exists?(domain: actor.domain, shortcode: 'missing')).to be(false)
  end

  it 'retains a cached attachment if the replacement advertised by the sender fails to load' do
    emoji = Fabricate(:custom_emoji, domain: actor.domain, shortcode: 'wave')
    url = 'https://peer.test/emoji/replaced.png'
    stub_request(:get, url).to_return(status: 404)
    tag = { 'type' => 'Emoji', 'name' => ':wave:', 'icon' => { 'url' => url } }
    deliver_to_inbox(like(10, content: ':wave:', tag: [tag]))
    expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to eq(emoji)
    expect(emoji.reload.image_file_name).to be_present
    expect(a_request(:get, url)).to have_been_made.once
  end

  it 'keeps the animated original advertised by Misskey and supplies its static preview', :attachment_processing do
    url = 'https://peer.test/emoji/wave.gif'
    gif = Rails.root.join('spec/fixtures/files/avatar.gif').binread
    stub_request(:get, url).to_return(body: gif, headers: { 'Content-Type' => 'image/gif' })
    tag = { 'type' => 'Emoji', 'name' => ':wave:', 'icon' => { 'type' => 'Image', 'mediaType' => 'image/gif', 'url' => url } }
    deliver_to_inbox(like(8, type: 'EmojiReact', content: ':wave:', tag: [tag]))

    emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
    expect(File.binread(emoji.image.path(:original))).to eq(gif)
    expect(emoji.reload.image_file_size).to eq(gif.bytesize)
    row = Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole
    expect(row).to include(name: 'wave@peer.test', url: end_with(emoji.image.url(:original)), static_url: end_with(emoji.image.url(:static)), bytes: gif.bytesize)
    expect(row[:url]).not_to eq(row[:static_url])
  end

  it 'downloads newly advertised artwork once and reuses it for subsequent reactions without tags' do
    image = 'https://peer.test/media/cat.png'
    stub_request(:get, image).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
    tag = { 'type' => 'Emoji', 'name' => ':cat:', 'id' => 'https://peer.test/emojis/cat', 'icon' => { 'type' => 'Image', 'url' => image } }
    deliver_to_inbox(like(8, content: ':cat:', tag: [tag]))
    emoji = CustomEmoji.find_by!(shortcode: 'cat', domain: actor.domain)
    expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to eq(emoji)
    deliver_to_inbox(like(9, content: ':cat@.:'))
    expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to eq(emoji)
    expect(a_request(:get, image)).to have_been_made.once
  end

  it 'repairs missing cached artwork using its previously advertised URL' do
    url = 'https://peer.test/emoji/cached.png'
    emoji = Fabricate(:custom_emoji, domain: actor.domain, shortcode: 'cached')
    emoji.update_columns(image_remote_url: url, image_file_name: nil)
    stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
    deliver_to_inbox(like(10, content: ':cached:'))
    expect(post.favourites.sole.wxw_status_reaction.custom_emoji_id).to eq(emoji.id)
    expect(emoji.reload.image_file_name).to be_present
    expect(a_request(:get, url)).to have_been_made.once
  end

  it 'reads unstyled Mastodon Likes and supplies local custom tags on outgoing activities' do
    deliver_to_inbox(like(4))
    expect(post.favourites.sole.wxw_status_reaction.name).to be_nil
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to be_empty
    local = Fabricate(:user).account
    remote_post = Fabricate(:status, account: actor, uri: "#{actor.uri}/notes/1")
    emoji = Fabricate(:custom_emoji)
    prefix = "#{ActivityPub::TagManager.instance.uri_for(local)}#likes/"
    first = described_class.new.set(local, remote_post, ":#{emoji.shortcode}:")
    activity = Wxw::ReactionDelivery.where(account: local).last.payload
    expect(activity).to include('type' => 'Like', 'id' => "#{prefix}#{first.id}", 'content' => ":#{emoji.shortcode}:")
    expect(activity.fetch('tag').sole).to include('type' => 'Emoji', 'name' => ":#{emoji.shortcode}:")
    replacement = described_class.new.set(local, remote_post, '👍')
    expect(replacement.id).not_to eq(first.id)
    payloads = Wxw::ReactionDelivery.where(account: local).order(:id).pluck(:payload)
    expect(payloads.sole).to include('type' => 'Like', 'id' => "#{prefix}#{replacement.id}", 'content' => '👍')
    described_class.new.remove(local, remote_post)
    expect(Wxw::ReactionDelivery.where(account: local)).to be_empty
  end

  it 'sends a plain native Like and only puts a heart on the replacement explicitly selected by the user' do
    local = Fabricate(:user).account
    remote_post = Fabricate(:status, account: actor, uri: "#{actor.uri}/notes/heart")
    native = FavouriteService.new.call(local, remote_post)
    bare = Wxw::ReactionDelivery.where(account: local).sole.payload
    expect(bare).to include('type' => 'Like', 'object' => remote_post.uri)
    expect(bare.keys & %w(content tag)).to be_empty
    explicit = described_class.new.set(local, remote_post, '❤️')
    expect(explicit.id).not_to eq(native.id)
    expect(remote_post.reload.favourites_count).to eq(1)
    payload = Wxw::ReactionDelivery.where(account: local).sole.payload
    expect(payload).to include('type' => 'Like', 'content' => '❤️')
  end

  it 'handles explicit and unmarked inbound Likes for the same post, including a delayed Undo' do
    plain = like(20)
    explicit = like(21, content: '❤')
    replacement = like(22)
    deliver_to_inbox(plain)
    deliver_to_inbox(explicit)
    undo(plain)
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to eq([{ name: '❤️', count: 1 }])
    deliver_to_inbox(replacement)
    undo(explicit)
    expect(post.reload.favourites_count).to eq(1)
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to be_empty
    undo(replacement)
    expect(post.reload.favourites_count).to eq(0)
  end

  it 'delivers the Undo of an ordinary favourite before the replacement reaction' do
    local = Fabricate(:user).account
    remote_post = Fabricate(:status, account: actor, uri: "#{actor.uri}/notes/1")
    favourite = Favourite.create!(account: local, status: remote_post)
    received = []
    stub_request(:post, actor.inbox_url).to_return do |request|
      received << JSON.parse(request.body)
      { status: 202 }
    end

    replacement = described_class.new.set(local, remote_post, '🎉')
    key = Wxw::ReactionDelivery.where(account: local).distinct.pluck(:ordering_key).sole
    Wxw::ReactionDeliveryWorker.new.perform(key)
    expect(received.pluck('type')).to eq(%w(Undo Like))
    expect(received.first.dig('object', 'id')).to eq("#{ActivityPub::TagManager.instance.uri_for(local)}#likes/#{favourite.id}")
    expect(received.last).to include('id' => "#{ActivityPub::TagManager.instance.uri_for(local)}#likes/#{replacement.id}", 'object' => remote_post.uri, 'content' => '🎉')
  end

  it 'undoes an already delivered legacy Like using its stored activity ID' do
    local = Fabricate(:user).account
    remote_post = Fabricate(:status, account: actor, uri: "#{actor.uri}/notes/1")
    favourite = Favourite.create!(account: local, status: remote_post)
    actor_uri = ActivityPub::TagManager.instance.uri_for(local)
    legacy_id = "#{actor_uri}#likes/#{favourite.id}/#{SecureRandom.uuid}"
    Wxw::StatusReaction.create!(favourite: favourite, account: local, name: '🍮', activity_uri: legacy_id, inboxes: [actor.inbox_url])

    replacement = described_class.new.set(local, remote_post, '🎉')
    undo, new_like = Wxw::ReactionDelivery.where(account: local).order(:id).pluck(:payload)
    expect(undo).to include('type' => 'Undo', 'object' => include('id' => legacy_id, 'content' => '🍮'))
    expect(new_like).to include('type' => 'Like', 'id' => "#{actor_uri}#likes/#{replacement.id}", 'content' => '🎉')
  end
end
