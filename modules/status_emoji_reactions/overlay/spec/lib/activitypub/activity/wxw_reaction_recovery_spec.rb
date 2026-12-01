# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::ReactionRecoveryWorker do
  let(:author) { Fabricate(:remote_account, username: 'alice', domain: 'author.example', followers_url: 'https://author.example/users/alice/followers') }
  let(:reactor) { Fabricate(:remote_account, username: 'bob', domain: 'peer.example') }
  let(:reader) { Fabricate(:user).account }
  let(:bob_follower) { Fabricate(:user).account }
  let(:target) { "#{author.uri}/statuses/317" }
  let(:public_audience) { 'https://www.w3.org/ns/activitystreams#Public' }
  let(:note) { { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => target, 'type' => 'Note', 'attributedTo' => author.uri, 'content' => 'from A', 'to' => [public_audience] } }
  let(:requests) { [] }
  let(:pending) { Wxw::StatusReaction.where(pending_status_uri: target) }

  def activity(account: reactor, id: '1', key: '🍮')
    { 'type' => 'Like', 'id' => "#{account.uri}/likes/#{id}", 'actor' => account.uri, 'object' => target, 'content' => key }
  end

  def deliver(json, actor: reactor)
    ActivityPub::Activity.factory(json, actor, delivery: true).perform
  end

  def serve(document = note, code: 200, &block)
    stub_request(:get, target).to_return do |request|
      requests << request
      block&.call
      { status: code, body: document.to_json, headers: { 'Content-Type' => 'application/activity+json' } }
    end
  end

  def recover
    described_class.new.perform(target)
  end

  it 'fetches one original for several actors, retains emoji and plain Likes, and never creates a boost' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    other = Fabricate(:remote_account, domain: 'also.example')
    deliver(activity)
    deliver(activity)
    deliver(activity(account: other).except('content'), actor: other)
    expect(pending.count).to eq(2)
    serve
    recover
    recover
    status = Status.find_by!(uri: target)
    expect(requests.size).to eq(1)
    expect(Wxw::StatusReaction.snapshots([status.id]).dig(status.id, :reactions)).to eq([{ name: '🍮', count: 1 }])
    expect(status.favourites.count).to eq(2)
    expect(Status.where(reblog: status)).to be_empty
    expect(pending).to be_empty
  end

  it 'recovers an ordinary favourite for an unknown shortcode without artwork' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    deliver(activity(key: ':internal:'))
    expect(pending.count).to eq(1)
    serve
    recover
    status = Status.find_by!(uri: target)
    expect(Wxw::StatusReaction.snapshots([status.id]).dig(status.id, :reactions)).to be_empty
    expect(status.favourites.sole.wxw_status_reaction.activity_uri).to eq(activity.fetch('id'))
    expect(a_request(:get, %r{https://peer\.example/})).not_to have_been_made
  end

  it 'also recovers unlisted originals' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    deliver(activity)
    serve(note.merge('to' => [author.followers_url], 'cc' => [public_audience]))
    recover
    expect(Status.find_by!(uri: target)).to be_unlisted_visibility
    expect(pending).to be_empty
  end

  it 'uses the original author’s confirmed local follower and keeps the reaction pending until the reactor can see it' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    Fabricate(:follow, account: reader, target_account: author)
    deliver(activity)
    serve(note.merge('to' => [author.followers_url]))
    recover
    status = Status.find_by!(uri: target)
    expect(status).to be_private_visibility
    expect(requests.sole.headers.fetch('Signature')).to include(%(keyId="#{reader.keypair(type: :rsa).full_uri}"))
    expect(StatusPolicy.new(reader, status)).to be_show
    expect(StatusPolicy.new(bob_follower, status)).not_to be_show
    expect(pending.count).to eq(1)
    expect(status.favourites).to be_empty
    Fabricate(:follow, account: reactor, target_account: author)
    recover
    expect(status.favourites.reload.sole.wxw_status_reaction.name).to eq('🍮')
    expect(requests.size).to eq(1)
  end

  it 'does not import a private object on the strength of a Like or an unapproved follow' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    Fabricate(:follow_request, account: reader, target_account: author)
    deliver(activity)
    serve(note.merge('to' => [author.followers_url]))
    recover
    expect(Status.exists?(uri: target)).to be(false)
    expect(pending.count).to eq(1)
  end

  it 'can fetch for a follower of the original author even when nobody locally follows the reactor' do
    Fabricate(:follow, account: reader, target_account: author)
    Fabricate(:follow, account: reactor, target_account: author)
    deliver(activity)
    serve(note.merge('to' => [author.followers_url]))
    recover
    expect(Status.find_by!(uri: target).favourites.sole.wxw_status_reaction.name).to eq('🍮')
  end

  it 'verifies private access again with the actual author’s follower for an opaque status URI' do
    allow(self).to receive(:target).and_return('https://author.example/notes/opaque')
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    Fabricate(:follow, account: reader, target_account: author)
    deliver(activity)
    serve(note.merge('to' => [author.followers_url]))
    recover
    expect(requests.size).to eq(2)
    expect(requests.last.headers.fetch('Signature')).to include(reader.keypair(type: :rsa).full_uri)
    expect(Status.find_by!(uri: target)).to be_private_visibility
    expect(pending.count).to eq(1)
  end

  it 'ignores changed attribution on a signed fetch' do
    Fabricate(:follow, account: reader, target_account: author)
    deliver(activity)
    serve(note.merge('attributedTo' => 'https://author.example/users/other'))
    recover
    expect(Status.exists?(uri: target)).to be(false)
    expect(pending.count).to eq(1)
  end

  it 'keeps the Like when the document does not identify the requested original' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    deliver(activity)
    serve(note.merge('id' => "#{target}/different"))
    recover
    expect(Status.exists?(uri: target)).to be(false)
    expect(pending.count).to eq(1)
  end

  it 'retries temporary failures and stops polling a gone original without losing the Like' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    deliver(activity)
    serve({}, code: 503)
    expect { recover }.to raise_error(Mastodon::UnexpectedResponseError)
    expect(pending.sole.retry_at).to be_within(5.seconds).of(15.minutes.from_now)
    travel_to(16.minutes.from_now) do
      serve({}, code: 410)
      recover
      expect(pending.sole.retry_at).to be_nil
      expect(pending.sole.expires_at).to be_nil
      recover
      expect(requests.size).to eq(2)
      status = Fabricate(:status, account: author, uri: target)
      recover
      expect(status.favourites.sole.wxw_status_reaction.name).to eq('🍮')
    end
  end

  it 'does not import a direct post even if a local reader follows its author' do
    Fabricate(:follow, account: reader, target_account: author)
    deliver(activity)
    serve(note.merge('to' => [reactor.uri]))
    recover
    expect(Status.exists?(uri: target)).to be(false)
    expect(pending.count).to eq(1)
  end

  it 'keeps an unrelated or temporarily inaccessible reaction for normal delivery of the original' do
    deliver(activity)
    recover
    expect(pending.count).to eq(1)
    expect(a_request(:get, target)).not_to have_been_made
    expect(described_class).to receive(:perform_async).with(target)
    status = Fabricate(:status, account: author, uri: target)
    recover
    expect(status.favourites.reload.sole.wxw_status_reaction.name).to eq('🍮')
  end

  it 'can retry after an unavailable original and replay custom emoji data' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    emoji_uri = 'https://origin.example/emojis/cat'
    image = 'https://cdn.example/cat.png'
    document = { '@context' => 'https://www.w3.org/ns/activitystreams', 'type' => 'Emoji', 'id' => emoji_uri, 'name' => ':cat:', 'icon' => { 'url' => image } }
    stub_request(:get, emoji_uri).to_return(body: document.to_json, headers: { 'Content-Type' => 'application/activity+json' })
    stub_request(:get, image).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
    json = activity(key: ':cat:').merge('type' => 'EmojiReact', 'tag' => [{ 'type' => 'Emoji', 'name' => 'cat', 'id' => emoji_uri }])
    deliver(json)
    serve({}, code: 404)
    recover
    expect(pending.sole.payload.fetch('tag')).to include('name' => ':cat:', 'id' => emoji_uri)
    expect(a_request(:get, emoji_uri)).not_to have_been_made
    allow(described_class).to receive(:perform_async)
    travel_to(2.days.from_now) { Wxw::ReactionRecoveryScheduler.new.perform }
    expect(described_class).to have_received(:perform_async).with(target).once
    serve
    travel_to(2.days.from_now) do
      author.update!(last_webfingered_at: Time.current)
      recover
    end
    expect(a_request(:get, image)).to have_been_made.once
    expect(Status.find_by!(uri: target).favourites.sole.wxw_status_reaction.custom_emoji).to eq(CustomEmoji.find_by!(shortcode: 'cat', domain: 'origin.example'))
  end

  it 'honours a URI-only Undo between looking up the original and recording a pending reaction' do
    json = activity
    incoming = ActivityPub::Activity.factory(json, reactor)
    allow(incoming).to receive(:status_from_uri).with(target).and_wrap_original do |lookup, uri|
      status = lookup.call(uri)
      deliver({ 'type' => 'Undo', 'actor' => reactor.uri, 'object' => json.fetch('id') })
      status
    end

    incoming.perform
    expect(pending).to be_empty
    expect(described_class.jobs).to be_empty
    deliver(json)
    expect(pending).to be_empty
  end

  it 'remembers a replacement and an Undo that arrives while the original is being fetched' do
    Fabricate(:follow, account: bob_follower, target_account: reactor)
    first = activity
    second = activity(id: '2', key: '👍')
    deliver(first)
    deliver(second)
    expect(pending.sole.activity_uri).to eq(second['id'])
    expect(Wxw::StatusReaction.find_by!(activity_uri: first['id']).expires_at).to be_within(5.seconds).of(7.days.from_now)
    serve { deliver({ 'type' => 'Undo', 'actor' => reactor.uri, 'object' => second['id'] }) }
    recover
    deliver(first)
    deliver(second)
    expect(pending).to be_empty
    expect(Status.find_by!(uri: target).favourites).to be_empty
    travel_to(8.days.from_now) { Wxw::StatusReaction.prune_expired }
    expect(Wxw::StatusReaction.where(activity_uri: [first['id'], second['id']])).to be_empty
  end

  it 'retains an embedded Undo that precedes the Like and ignores invalid or missing local targets' do
    json = activity
    deliver({ 'type' => 'Undo', 'actor' => reactor.uri, 'object' => json })
    deliver(json)
    ['bear:missing-target', nil, 42, "#{ActivityPub::TagManager.instance.uri_for(reader)}/statuses/123", { 'id' => [] }].each_with_index do |object, index|
      deliver(activity(id: "bad#{index}").merge('object' => object))
    end
    expect(Wxw::StatusReaction.where.not(pending_status_uri: nil)).to be_empty
    expect(a_request(:get, target)).not_to have_been_made
  end
end
