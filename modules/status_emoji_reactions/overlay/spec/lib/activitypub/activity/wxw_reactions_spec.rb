# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::StatusReactionService do
  let(:actor) { Fabricate(:account, domain: 'peer.test', protocol: :activitypub, uri: 'https://peer.test/users/cat', inbox_url: 'https://peer.test/inbox') }
  let(:post) { Fabricate(:status, account: Fabricate(:user).account) }
  let(:target) { ActivityPub::TagManager.instance.uri_for(post) }

  def like(id, **fields)
    { 'id' => "#{actor.uri}/likes/#{id}", 'type' => 'Like', 'actor' => actor.uri, 'object' => target }.merge(fields.stringify_keys)
  end

  def deliver_to_inbox(json, sender = actor)
    ActivityPub::ProcessActivityService.new.call(json.reverse_merge('@context' => 'https://www.w3.org/ns/activitystreams').to_json, sender)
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

  it 'honours a URI-only Undo received while downloading the reaction image' do
    image = 'https://peer.test/emoji/cat.png'
    activity = like(11, type: 'EmojiReact', content: ':cat:', tag: [{ 'type' => 'Emoji', 'name' => 'cat', 'icon' => { 'url' => image } }])
    stub_request(:get, image).to_return do
      undo(activity, by_id: true)
      { body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' } }
    end

    deliver_to_inbox(activity)
    deliver_to_inbox(activity)
    expect(a_request(:get, image)).to have_been_made.once
    expect(post.reload.favourites_count).to be_zero
    expect(post.favourites).to be_empty
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions)).to be_empty
  end

  it 'counts relayed emoji by their verified source and reuses its artwork on subsequent votes' do
    other = Fabricate(:remote_account, domain: actor.domain)
    advertised_url = 'https://peer.test/preview/cat.png'
    sources = [[actor, 'first.test', 'emojo.png', 'image/png'], [other, 'second.test', 'avatar.gif', 'image/gif']]
    activities = sources.map do |sender, domain, file, mime|
      uri = "https://#{domain}/emojis/cat"
      image = "https://images.test/#{domain}/#{file}"
      tag = { 'type' => 'Emoji', 'id' => uri, 'name' => 'cat', 'icon' => { 'url' => advertised_url } }
      document = tag.merge('@context' => 'https://www.w3.org/ns/activitystreams', 'icon' => { 'url' => image })
      stub_request(:get, uri).to_return(body: document.to_json, headers: { 'Content-Type' => 'application/activity+json' })
      stub_request(:get, image).to_return(body: Rails.root.join('spec/fixtures/files', file).binread, headers: { 'Content-Type' => mime })
      activity = like(12, type: 'EmojiReact', content: ':cat:', tag: [tag]).merge('actor' => sender.uri, 'id' => "#{sender.uri}/activities/12")
      deliver_to_inbox(activity, sender)
      activity
    end

    deliver_to_inbox(activities.first.merge('id' => "#{actor.uri}/activities/13"))
    expect(post.reload.favourites_count).to eq(2)
    expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).pluck(:name, :count)).to contain_exactly(['cat@first.test', 1], ['cat@second.test', 1])
    sources.each do |sender, domain, file, _mime|
      image = "https://images.test/#{domain}/#{file}"
      emoji = post.favourites.find_by!(account: sender).wxw_status_reaction.custom_emoji
      expect(emoji).to have_attributes(domain: domain, image_remote_url: image, image_file_size: Rails.root.join('spec/fixtures/files', file).size)
      expect(a_request(:get, "https://#{domain}/emojis/cat")).to have_been_made.once
      expect(a_request(:get, image)).to have_been_made.once
    end
    expect(a_request(:get, advertised_url)).not_to have_been_made
  end

  context 'when the source serves ActivityPub on a different domain from its accounts' do
    let(:source) { Fabricate(:account, domain: 'people.test', protocol: :activitypub, uri: 'https://social.people.test/users/alice') }
    let(:emoji_uri) { 'https://social.people.test/emojis/cat' }
    let(:image) { 'https://media.people.test/cat.png' }
    let(:tag) { { 'type' => 'Emoji', 'id' => emoji_uri, 'name' => ':cat:', 'icon' => { 'url' => image } } }

    before do
      stub_request(:get, image).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
    end

    def receive_note(sender = source, number: 1, emoji: tag)
      Follow.find_or_create_by!(account: post.account, target_account: sender)
      note = { 'type' => 'Note', 'id' => "#{sender.uri}/notes/#{number}", 'attributedTo' => sender.uri, 'content' => '<p>:cat:</p>', 'tag' => [emoji],
               'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'published' => 1.minute.ago.iso8601 }
      deliver_to_inbox({ 'type' => 'Create', 'id' => "#{note['id']}/create", 'actor' => sender.uri, 'object' => note }, sender)
      expect(Status.exists?(uri: note['id'])).to be(true)
    end

    def source_vote(tags = [], number: 20)
      body = like(number, type: 'EmojiReact', content: ':cat:', tag: tags).merge('id' => "#{source.uri}/activities/#{number}", 'actor' => source.uri)
      deliver_to_inbox(body, source)
    end

    def verify_object(emoji)
      stub_request(:get, emoji.fetch('id')).to_return(body: emoji.merge('@context' => 'https://www.w3.org/ns/activitystreams').to_json,
                                                      headers: { 'Content-Type' => 'application/activity+json' })
    end

    it 'applies the same object-domain media policy to cached artwork and existing votes' do
      source_vote([tag])
      emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
      allow(DomainBlock).to receive(:reject_media?).and_call_original
      expect(Wxw::ReactionEmojiService.new.call(source, 'cat', [])).to eq(emoji)
      expect(Wxw::RemoteEmojiImage.from_tag(source, tag)).to eq(emoji)
      expect(DomainBlock).to have_received(:reject_media?).with('social.people.test').twice

      Fabricate(:domain_block, domain: 'social.people.test', severity: :silence, reject_media: true)
      expect(Wxw::StatusReaction.asset(emoji)).to be_empty
      row = Wxw::StatusReaction.snapshots([post.id]).fetch(post.id).fetch(:reactions).sole
      expect(row).to eq(name: 'cat@people.test', count: 1)
    end

    %i(direct forwarded).each do |first|
      it "keeps the direct account domains and the forwarded object domain independent when #{first} arrives first" do
        neighbour = Fabricate(:account, domain: 'neighbours.test', protocol: :activitypub, uri: 'https://social.people.test/tenant/bob')
        verify_object(tag)
        relay = -> { deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag])) }
        relay.call if first == :forwarded
        source_vote([tag])
        Wxw::StatusReactionService.new.receive(neighbour, post, "#{neighbour.uri}/likes/11", ':cat:', [tag], target_uri: target)
        relay.call if first == :direct

        original = post.favourites.to_h { |vote| [vote.account_id, vote.wxw_status_reaction.custom_emoji_id] }
        expect(original.values.uniq.size).to eq(3)
        names = %w(cat@people.test cat@neighbours.test cat@social.people.test)
        expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).pluck(:name)).to match_array(names)
        receive_note(neighbour)
        receive_note
        expect(post.favourites.reload.to_h { |vote| [vote.account_id, vote.wxw_status_reaction.custom_emoji_id] }).to eq(original)
        expect(post.favourites.find_by!(account: actor).wxw_status_reaction.custom_emoji.domain).to eq('social.people.test')
        expect(a_request(:get, emoji_uri)).to have_been_made.once
      end
    end

    it 'keeps a verified account copy separate when the forwarded object server is offline' do
      receive_note
      source_vote([tag])
      stub_request(:get, emoji_uri).to_return(status: 503)
      deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag]))
      expect(post.favourites.find_by!(account: actor).wxw_status_reaction.name).to be_nil
      expect(post.favourites.find_by!(account: source).wxw_status_reaction.name).to eq(':cat@people.test:')
    end

    it 'uses only the object domain for a forwarded vote when other account caches exist' do
      verify_object(tag)
      deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag]))
      relay = post.favourites.sole.wxw_status_reaction
      %w(people.test archive.test).each_with_index do |domain, index|
        Fabricate(:account, domain: domain, protocol: :activitypub, uri: "https://social.people.test/users/alias#{index}")
        Fabricate(:custom_emoji, domain: domain, shortcode: 'cat', uri: emoji_uri, disabled: index.zero?, image: attachment_fixture('mini-static.gif'))
      end
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole)
        .to eq(Wxw::StatusReaction.asset(relay.custom_emoji).merge(name: 'cat@social.people.test', count: 1))
    end

    it 'keeps votes on both posts when a purged shortcode is restored with another object ID' do
      verify_object(tag)
      deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag]))
      favourite = post.favourites.sole
      old = favourite.wxw_status_reaction
      elsewhere = Fabricate(:status, account: post.account)
      described_class.new.receive(actor, elsewhere, "#{actor.uri}/likes/elsewhere", ':cat:', [tag], target_uri: ActivityPub::TagManager.instance.uri_for(elsewhere))
      previous = elsewhere.favourites.sole
      old.custom_emoji.destroy!
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole).to eq(name: 'cat@social.people.test', count: 1)
      other = Fabricate(:remote_account)
      url = 'https://cdn.other.test/new.gif'
      current = tag.merge('id' => "#{emoji_uri}-new", 'icon' => { 'url' => url })
      verify_object(current)
      stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      payload = like(22, type: 'EmojiReact', content: ':cat:', tag: [current]).merge('actor' => other.uri, 'id' => "#{other.uri}/likes/22")
      deliver_to_inbox(payload, other)

      expect(old.reload).to have_attributes(name: ':cat@social.people.test:', favourite_id: favourite.id)
      expect(previous.reload.wxw_status_reaction.name).to eq(old.name)
      counts = Wxw::StatusReaction.snapshots([post.id, elsewhere.id])
      [post, elsewhere].zip([2, 1]).each do |item, count|
        expect(counts.fetch(item.id).fetch(:reactions).sole).to include(name: 'cat@social.people.test', count: count, bytes: Rails.root.join('spec/fixtures/files/mini-static.gif').size)
        expect(item.reload.favourites_count).to eq(count)
      end
      described_class.new.undo(actor, old.activity_uri, post)
      expect(post.favourites.reload.sole.account).to eq(other)
      expect(Wxw::StatusReaction.snapshots([elsewhere.id]).dig(elsewhere.id, :reactions).sole[:count]).to eq(1)
    end

    it 'updates a relayed shortcode only after its origin confirms the new object' do
      verify_object(tag)
      deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag]))
      origin = post.favourites.sole.wxw_status_reaction
      url = 'https://media.people.test/next.gif'
      other_tag = tag.merge('id' => "#{emoji_uri}-new", 'icon' => { 'url' => url }, 'updated' => Time.current.iso8601)
      other = Fabricate(:remote_account)
      service = described_class.new
      stub_request(:get, other_tag.fetch('id')).to_return(status: 404)
      service.receive(other, post, "#{other.uri}/likes/22", ':cat:', [other_tag], target_uri: target)
      expect(post.favourites.find_by!(account: other).wxw_status_reaction.name).to be_nil
      expect(origin.reload.custom_emoji.uri).to eq(emoji_uri)
      source_vote([tag])
      verify_object(other_tag)
      stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      service.receive(other, post, "#{other.uri}/likes/23", ':cat:', [other_tag], target_uri: target)

      expect(origin.reload.custom_emoji.uri).to eq(other_tag['id'])
      expect(post.favourites.find_by!(account: source).wxw_status_reaction.custom_emoji.uri).to eq(emoji_uri)
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).pluck(:name, :count))
        .to contain_exactly(['cat@people.test', 1], ['cat@social.people.test', 2])
    end

    [%w(xn--bcher-kva.test bücher.test), %w(bücher.test xn--bcher-kva.test)].each do |actor_host, emoji_host|
      it "matches internationalized actor and Emoji origins when the actor uses #{actor_host}" do
        source.update!(uri: "https://#{actor_host}/users/alice")
        source_vote([tag.merge('id' => "https://#{emoji_host}:443/emojis/cat")])
        vote = post.favourites.sole.wxw_status_reaction
        local = Fabricate(:custom_emoji, shortcode: 'cat', image: attachment_fixture('emojo.png'))

        expect(vote.name).to eq(':cat@people.test:')
        expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole)
          .to include(name: 'cat@people.test', count: 1, bytes: local.image_file_size)
        expect(Wxw::StatusReaction.local_match_for(post, vote.name)).to eq(local)
      end
    end

    it 'keeps a borrowed Note image separate from direct votes after cache eviction' do
      source_vote([tag])
      vote = post.favourites.sole.wxw_status_reaction
      vote.custom_emoji.destroy!
      url = 'https://cdn.other.test/borrowed.gif'
      stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      receive_note(emoji: tag.merge('id' => 'https://other.test/emojis/cat', 'icon' => { 'url' => url }))
      local = Fabricate(:custom_emoji, shortcode: 'cat', image: attachment_fixture('mini-static.gif'))

      expect(CustomEmoji.find_by!(domain: source.domain, shortcode: 'cat').image_file_size).to eq(local.image_file_size)
      snapshot = -> { Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole }
      expect(snapshot.call).to eq(name: 'cat@people.test', count: 1)
      expect(Wxw::StatusReaction.local_match_for(post, vote.name)).to be_nil
      expect(Wxw::StatusReaction.merged_keys(post, ':cat:')).to eq([':cat:'])

      receive_note(number: 2, emoji: tag.merge('id' => "#{emoji_uri}-new"))
      expect(snapshot.call).to include(name: 'cat@people.test', count: 1, bytes: Rails.root.join('spec/fixtures/files/emojo.png').size)
    end

    it 'caches a replacement on a Note without reading or writing reaction tables' do
      source_vote([tag])
      vote = post.favourites.sole.wxw_status_reaction
      old_arrival = vote.reacted_at
      replacement = tag.merge('id' => "#{emoji_uri}-new")
      queries = []
      capture = ->(*args) { queries << args.last[:sql] if args.last[:sql].match?(/\bwxw_status_reaction(?:s|_counts)\b/) }
      ActiveSupport::Notifications.subscribed(capture, 'sql.active_record') do
        Wxw::RemoteEmojiImage.from_tag(source, replacement)
      end

      expect(queries).to be_empty
      expect(vote.reload).to have_attributes(name: ':cat@people.test:', reacted_at: old_arrival)
      expect(vote.custom_emoji.uri).to eq(replacement.fetch('id'))
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole[:count]).to eq(1)
    end

    it 'refreshes the artwork without moving the first voter behind a later voter' do
      receive_note
      source_vote([tag])
      favourite = post.favourites.sole
      arrived = favourite.wxw_status_reaction.reacted_at
      updated = favourite.updated_at
      later = Fabricate(:account, domain: source.domain, protocol: :activitypub, uri: 'https://social.people.test/users/second')
      described_class.new.receive(later, post, "#{later.uri}/likes/70", ':cat:', [tag], target_uri: target)
      url = 'https://media.people.test/revised.gif'
      stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      revised = tag.merge('updated' => Time.current.iso8601(6), 'icon' => { 'url' => url })
      receive_note(number: 2, emoji: revised)
      allow(Wxw::ReactionBroadcastWorker).to receive(:notify)
      source_vote([revised], number: 75)
      source_vote([revised], number: 76)

      vote = favourite.reload.wxw_status_reaction
      expect(vote.reacted_at).to eq(arrived)
      expect(favourite.updated_at).to eq(updated)
      expect(Wxw::StatusReaction.where(status_id: post.id).order(:reacted_at, :id).first).to eq(vote)
      expect(Wxw::ReactionBroadcastWorker).to have_received(:notify).with(post.id, nil, [[vote.name, 0, 2, kind_of(Integer), vote.custom_emoji_id]]).once
    end

    it 'broadcasts new image metadata when the same native filename is used for different bytes' do
      source_vote([tag])
      before = post.favourites.sole.wxw_status_reaction
      original = before.custom_emoji.image_file_name
      url = 'https://media.people.test/v2/cat.png'
      file = Rails.root.join('spec/fixtures/files/600x400.png').binread
      stub_request(:get, url).to_return(body: file, headers: { 'Content-Type' => 'image/png' })
      allow(Wxw::ReactionBroadcastWorker).to receive(:notify)
      updated = tag.merge('icon' => { 'url' => url })
      source_vote([updated], number: 81)
      source_vote([updated], number: 82)

      vote = post.favourites.sole.wxw_status_reaction
      expect(vote.custom_emoji).to have_attributes(image_file_name: original, image_file_size: file.bytesize)
      expect(vote.reacted_at).to eq(before.reacted_at)
      expect(Wxw::ReactionBroadcastWorker).to have_received(:notify).with(post.id, nil, [[vote.name, 0, 1, kind_of(Integer), vote.custom_emoji_id]]).once
    end

    it 'shares the native cached image between reactions and Notes from the same account domain' do
      second_url = 'https://media.people.test/second.png'
      last_url = 'https://media.people.test/last.gif'
      stub_request(:get, second_url).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
      stub_request(:get, last_url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      source_vote([tag.merge('updated' => 3.hours.ago.iso8601)])
      receive_note(emoji: tag.merge('updated' => 2.hours.ago.iso8601, 'icon' => { 'url' => second_url }))
      expect(CustomEmoji.find_by!(domain: source.domain, shortcode: 'cat').image_remote_url).to eq(second_url)

      source_vote([tag.merge('updated' => 1.hour.ago.iso8601, 'icon' => { 'url' => last_url })], number: 25)

      expect(post.favourites.sole.wxw_status_reaction.custom_emoji.image_remote_url).to eq(last_url)
      expect(a_request(:get, last_url)).to have_been_made.once
    end

    it 'preserves a recreated identity when an idless previous download completes after the switch' do
      original = tag.merge('updated' => 3.hours.ago.iso8601)
      receive_note(emoji: original)
      replacement = original.merge('id' => "#{emoji_uri}-new")
      stale_url = 'https://media.people.test/slow.gif'
      file = Rails.root.join('spec/fixtures/files/mini-static.gif').binread
      stub_request(:get, stale_url).to_return do
        receive_note(number: 2, emoji: replacement)
        { body: file, headers: { 'Content-Type' => 'image/gif' } }
      end
      source_vote([tag.except('id').merge('updated' => 1.hour.ago.iso8601, 'icon' => { 'url' => stale_url })])

      expect(post.favourites.sole.wxw_status_reaction.name).to be_nil
      emoji = CustomEmoji.find_by!(domain: source.domain, shortcode: 'cat')
      expect(emoji).to have_attributes(uri: replacement['id'], image_remote_url: image)
      expect(a_request(:get, image)).to have_been_made.twice
    end

    it 'retains existing votes when an account supplies the ID of an ID-less cached emoji' do
      source_vote([tag.except('id')])
      emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
      emoji.update_column(:uri, '')
      other = Fabricate(:account, domain: source.domain, protocol: :activitypub, uri: 'https://social.people.test/users/bob')
      described_class.new.receive(other, post, "#{other.uri}/likes/1", ':cat:', [tag], target_uri: target)

      expect(emoji.reload.uri).to eq(emoji_uri)
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole).to include(name: 'cat@people.test', count: 2)
      expect(a_request(:get, image)).to have_been_made.twice
    end

    it 'keeps an ID-less account image when a Note also uses another origin for that shortcode' do
      source_vote([tag.except('id')])
      url = 'https://other.test/cat.gif'
      third_party = tag.merge('id' => 'https://other.test/emojis/cat', 'icon' => { 'url' => url }, 'updated' => 1.hour.ago.iso8601)
      stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/mini-static.gif').binread, headers: { 'Content-Type' => 'image/gif' })
      receive_note(emoji: third_party)

      emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
      expect(emoji).to have_attributes(uri: nil, image_remote_url: image)
      expect(a_request(:get, url)).not_to have_been_made
    end

    it 'uses the account artwork from an ID-less Note after a third-party Note used that shortcode' do
      receive_note(actor)
      url = 'https://peer.test/cat.png'
      file = Rails.root.join('spec/fixtures/files/600x400.png').binread
      stub_request(:get, url).to_return(body: file, headers: { 'Content-Type' => 'image/png' })
      direct = tag.except('id').merge('icon' => { 'url' => url })
      receive_note(actor, number: 2, emoji: direct)
      deliver_to_inbox(like(22, type: 'EmojiReact', content: ':cat:'))

      expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to have_attributes(domain: actor.domain, uri: nil, image_file_size: file.bytesize)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it 'installs the new object if only the old attachment changed during its download' do
      receive_note
      old_url = 'https://media.people.test/refreshed.png'
      new_url = 'https://media.people.test/new.png'
      stub_request(:get, old_url).to_return(body: Rails.root.join('spec/fixtures/files/600x400.png').binread, headers: { 'Content-Type' => 'image/png' })
      file = Rails.root.join('spec/fixtures/files/monochrome.png').binread
      stub_request(:get, new_url).to_return do
        receive_note(number: 2, emoji: tag.merge('icon' => { 'url' => old_url }))
        { body: file, headers: { 'Content-Type' => 'image/png' } }
      end
      replacement = tag.merge('id' => "#{emoji_uri}-new", 'icon' => { 'url' => new_url })
      source_vote([replacement])

      expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to have_attributes(uri: replacement['id'], image_file_size: file.bytesize, image_remote_url: new_url)
      expect(a_request(:get, new_url)).to have_been_made.once
    end

    it 'fetches a replacement object even when it reuses the original media URL without a timestamp' do
      source_vote([tag])
      replacement = tag.merge('id' => "#{emoji_uri}-replacement")
      file = Rails.root.join('spec/fixtures/files/600x400.png').binread
      stub_request(:get, image).to_return(body: file, headers: { 'Content-Type' => 'image/png' })
      source_vote([replacement], number: 25)
      source_vote([replacement], number: 26)
      expect(post.favourites.sole.wxw_status_reaction.custom_emoji).to have_attributes(uri: replacement['id'], image_file_size: file.bytesize)
      expect(a_request(:get, image)).to have_been_made.twice
    end

    it 'keeps the installed object when another ID finishes downloading for the same account slot' do
      receive_note
      other = Fabricate(:account, domain: source.domain, protocol: :activitypub, uri: 'https://social.people.test/users/bob')
      fast = tag.merge('id' => "#{emoji_uri}-fast")
      slow = tag.merge('id' => "#{emoji_uri}-slow", 'icon' => { 'url' => 'https://media.people.test/slow.png' })
      stub_request(:get, slow.dig('icon', 'url')).to_return do
        source_vote([fast])
        { body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' } }
      end
      described_class.new.receive(other, post, "#{other.uri}/likes/55", ':cat:', [slow], target_uri: target)

      expect(post.favourites.find_by!(account: source).wxw_status_reaction.custom_emoji.uri).to eq(fast['id'])
      expect(post.favourites.find_by!(account: other).wxw_status_reaction.name).to be_nil
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole).to include(name: 'cat@people.test', count: 1)
    end

    it 'accepts a third-party Emoji on a Note without treating the publisher as its source for reactions' do
      receive_note(actor)
      expect(CustomEmoji.find_by!(shortcode: 'cat', domain: actor.domain)).to have_attributes(uri: emoji_uri, image_file_name: be_present)
      stub_request(:get, emoji_uri).to_return(status: 503)
      deliver_to_inbox(like(21, type: 'EmojiReact', content: ':cat:', tag: [tag]))
      expect(post.favourites.sole.wxw_status_reaction.name).to be_nil
      expect(a_request(:get, emoji_uri)).to have_been_made.once
    end
  end

  it 'falls back to a favourite for unconfirmed or media-blocked sources' do
    uri = 'https://origin.test/emojis/cat'
    image = 'https://origin.test/images/cat.png'
    tag = { 'type' => 'Emoji', 'id' => uri, 'name' => 'cat', 'icon' => { 'url' => image } }
    document = tag.merge('@context' => 'https://www.w3.org/ns/activitystreams', 'name' => ':dog:')
    stub_request(:get, uri).to_return(body: document.to_json, headers: { 'Content-Type' => 'application/activity+json' })
    Fabricate(:custom_emoji, shortcode: 'cat', domain: actor.domain)
    deliver_to_inbox(like(14, type: 'EmojiReact', content: ':cat:', tag: [tag]))
    expect(post.favourites.reload.sole.wxw_status_reaction.name).to be_nil
    expect(a_request(:get, uri)).to have_been_made.once

    Fabricate(:domain_block, domain: 'origin.test', reject_media: true)
    deliver_to_inbox(like(15, type: 'EmojiReact', content: ':cat:', tag: [tag]))
    expect(post.favourites.reload.sole.wxw_status_reaction.name).to be_nil
    expect(a_request(:get, uri)).to have_been_made.once
    expect(a_request(:get, image)).not_to have_been_made
  end

  it 'uses an already local emoji only for its canonical URI' do
    emoji = Fabricate(:custom_emoji, shortcode: 'cat')
    uri = ActivityPub::TagManager.instance.uri_for(emoji)
    tag = { 'type' => 'Emoji', 'id' => uri, 'name' => 'cat', 'icon' => { 'url' => 'https://peer.test/preview.png' } }
    deliver_to_inbox(like(16, type: 'EmojiReact', content: ':cat:', tag: [tag]))
    expect(post.favourites.sole.wxw_status_reaction).to have_attributes(name: ':cat:', custom_emoji: emoji)
    deliver_to_inbox(like(17, type: 'EmojiReact', content: ':cat:', tag: [tag.merge('id' => "#{uri}0")]))
    expect(post.favourites.reload.sole.wxw_status_reaction.name).to be_nil
    expect(a_request(:get, 'https://peer.test/preview.png')).not_to have_been_made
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
    url = 'https://cdn.test/emoji/wave.gif'
    gif = Rails.root.join('spec/fixtures/files/avatar.gif').binread
    stub_request(:get, url).to_return(body: gif, headers: { 'Content-Type' => 'image/gif' })
    tag = { 'type' => 'Emoji', 'id' => nil, 'name' => ':wave:', 'icon' => { 'type' => 'Image', 'mediaType' => 'image/gif', 'url' => url } }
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

  ['https://peer.test/emojis/wave', ''].each do |uri|
    it "refreshes a changed image URL when the Emoji ID is #{uri.empty? ? 'empty' : 'present'}" do
      old_url = 'https://peer.test/wave.png'
      new_url = 'https://peer.test/wave.gif'
      stub_request(:get, old_url).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
      new_file = Rails.root.join('spec/fixtures/files/mini-static.gif').binread
      stub_request(:get, new_url).to_return(body: new_file, headers: { 'Content-Type' => 'image/gif' })
      first = { 'type' => 'Emoji', 'id' => uri, 'name' => ':wave:', 'icon' => { 'url' => old_url }, 'updated' => 2.hours.ago.iso8601 }
      newer = first.merge('updated' => 1.hour.ago.iso8601, 'icon' => { 'url' => new_url })

      [first, newer, newer].each_with_index { |tag, i| deliver_to_inbox(like(31 + i, content: ':wave:', tag: [tag])) }

      expect(post.favourites.sole.wxw_status_reaction.custom_emoji.image_remote_url).to eq(new_url)
      expect(Wxw::StatusReaction.snapshots([post.id]).dig(post.id, :reactions).sole).to include(count: 1, bytes: new_file.bytesize)
      expect(a_request(:get, old_url)).to have_been_made.once
      expect(a_request(:get, new_url)).to have_been_made.once
    end
  end

  it 'refreshes the same image URL once for a newer source revision' do
    url = 'https://peer.test/wave.png'
    original = Rails.root.join('spec/fixtures/files/emojo.png').binread
    replacement = Rails.root.join('spec/fixtures/files/mini-static.gif').binread
    stub_request(:get, url).to_return({ body: original, headers: { 'Content-Type' => 'image/png' } }, { body: replacement, headers: { 'Content-Type' => 'image/gif' } })
    tag = { 'type' => 'Emoji', 'id' => 'https://peer.test/emojis/wave', 'name' => ':wave:', 'icon' => { 'url' => url } }

    travel_to(2.hours.ago) { deliver_to_inbox(like(34, content: ':wave:', tag: [tag])) }
    tag['updated'] = 1.hour.ago.iso8601
    [35, 36].each { |number| deliver_to_inbox(like(number, content: ':wave:', tag: [tag])) }
    expect(post.favourites.sole.wxw_status_reaction.custom_emoji.image_file_size).to eq(replacement.bytesize)
    expect(a_request(:get, url)).to have_been_made.twice
  end

  it 'reuses the cached image when a reaction identifies the Emoji without advertising artwork' do
    url = 'https://peer.test/wave.png'
    stub_request(:get, url).to_return(body: Rails.root.join('spec/fixtures/files/emojo.png').binread, headers: { 'Content-Type' => 'image/png' })
    tag = { 'type' => 'Emoji', 'id' => 'https://peer.test/emojis/wave', 'name' => ':wave:', 'icon' => { 'url' => url }, 'updated' => 1.hour.ago.iso8601 }
    deliver_to_inbox(like(31, content: ':wave:', tag: [tag]))
    deliver_to_inbox(like(32, content: ':wave:', tag: [tag.except('icon').merge('updated' => Time.current.iso8601)]))

    emoji = post.favourites.sole.wxw_status_reaction.custom_emoji
    expect(emoji).to have_attributes(uri: tag['id'], image_remote_url: url)
    expect(a_request(:get, url)).to have_been_made.once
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
