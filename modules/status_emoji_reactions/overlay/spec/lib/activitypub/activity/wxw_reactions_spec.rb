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
    ActivityPub::Activity.factory(json, actor).perform
  end

  def undo(activity)
    deliver_to_inbox('id' => "#{activity['id']}/undo", 'type' => 'Undo', 'actor' => actor.uri, 'object' => activity)
  end

  it 'recognizes the Misskey field before content and ignores delayed replay or Undo of a replaced activity' do
    a = like(1, _misskey_reaction: '🍮', content: '😮')
    b = like(2, content: '👍')
    deliver_to_inbox(a)
    expect(post.favourites.sole.wxw_status_reaction.name).to eq('🍮')
    deliver_to_inbox(b)
    undo(a)
    deliver_to_inbox(a)
    expect(post.favourites.sole.wxw_status_reaction.name).to eq('👍')
    undo(b)
    expect(post.favourites.reload).to be_empty
    deliver_to_inbox(b)
    expect(post.favourites.reload).to be_empty
    c = like(3)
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

  it 'counts an unknown shortcode without advertised artwork as an ordinary heart without fetching it' do
    Fabricate(:custom_emoji, shortcode: 'internal', domain: 'other.test')
    json = like(7, _misskey_reaction: ':internal:')
    deliver_to_inbox(json)
    expect(post.favourites.sole.wxw_status_reaction.name).to be_nil
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to eq([{ name: '❤️', count: 1 }])
    expect(a_request(:get, %r{https://peer\.test/})).not_to have_been_made
    undo(json)
    expect(post.favourites.reload).to be_empty
  end

  it 'keeps the animated original advertised by Misskey and supplies its static preview' do
    url = 'https://peer.test/emoji/wave.gif'
    gif = Rails.root.join('spec/fixtures/files/avatar.gif').binread
    stub_request(:get, url).to_return(body: gif, headers: { 'Content-Type' => 'image/gif' })
    tag = { 'type' => 'Emoji', 'name' => ':wave:', 'icon' => { 'type' => 'Image', 'mediaType' => 'image/gif', 'url' => url } }
    deliver_to_inbox(like(8, _misskey_reaction: ':wave:', tag: [tag]))

    emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
    expect(File.binread(emoji.image.path(:original))).to eq(gif)
    row = Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole
    expect(row).to include(name: 'wave@peer.test', url: end_with(emoji.image.url(:original)), static_url: end_with(emoji.image.url(:static)))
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

  it 'reads unstyled Mastodon Likes and supplies local custom tags on outgoing activities' do
    deliver_to_inbox(like(4))
    expect(Wxw::StatusReaction.snapshots([post.id]).fetch(post.id).fetch(:reactions).sole[:name]).to eq('❤️')
    local = Fabricate(:user).account
    remote_post = Fabricate(:status, account: actor, uri: "#{actor.uri}/notes/1")
    emoji = Fabricate(:custom_emoji)
    prefix = "#{ActivityPub::TagManager.instance.uri_for(local)}#likes/"
    first = described_class.new.set(local, remote_post, ":#{emoji.shortcode}:")
    activity = Wxw::ReactionDelivery.where(account: local).last.payload
    expect(activity).to include('type' => 'Like', 'id' => "#{prefix}#{first.id}", '_misskey_reaction' => ":#{emoji.shortcode}:")
    expect(activity.fetch('tag').sole).to include('type' => 'Emoji')
    replacement = described_class.new.set(local, remote_post, '👍')
    expect(replacement.id).not_to eq(first.id)
    payloads = Wxw::ReactionDelivery.where(account: local).order(:id).pluck(:payload)
    expect(payloads.sole).to include('type' => 'Like', 'id' => "#{prefix}#{replacement.id}", 'content' => '👍')
    described_class.new.remove(local, remote_post)
    expect(Wxw::ReactionDelivery.where(account: local)).to be_empty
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
