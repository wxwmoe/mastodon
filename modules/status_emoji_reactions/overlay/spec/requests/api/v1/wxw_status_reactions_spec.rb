# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Status emoji reactions' do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read write') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:status) { Fabricate(:status, account: Fabricate(:user).account) }
  let(:path) { "/api/v1/wxw/statuses/#{status.id}/reactions" }

  def named(emoji)
    "#{path}/#{ERB::Util.url_encode(emoji)}"
  end

  it 'advertises status reactions only in /api/v2/instance' do
    get '/api/v2/instance'
    statuses = response.parsed_body.fetch('configuration').fetch('statuses')
    expect(statuses.fetch('wxw_reaction')).to be(true)
    expect(statuses.keys).to end_with(*statuses.keys.grep(/\Awxw_/))

    get '/api/v1/instance'
    expect(response.parsed_body.fetch('configuration').fetch('statuses')).not_to have_key('wxw_reaction')
  end

  it 'keeps separate rosters for the direct account domains and the forwarded object domain' do
    origin = 'https://social.example'
    actor = Fabricate(:remote_account)
    files = Rails.root.join('spec/fixtures/files')
    tags = %w(first second).zip(%w(emojo.png mini-static.gif)).map do |tenant, filename|
      url = "#{origin}/media/#{filename}"
      stub_request(:get, url).to_return(body: files.join(filename).binread, headers: { 'Content-Type' => filename.ends_with?('.gif') ? 'image/gif' : 'image/png' })
      { 'id' => "#{origin}/emojis/#{tenant}", 'type' => 'Emoji', 'name' => ':cat:', 'icon' => { 'url' => url } }
    end
    stub_request(:get, tags.first['id']).to_return(body: tags.first.merge('@context' => 'https://www.w3.org/ns/activitystreams').to_json,
                                                  headers: { 'Content-Type' => 'application/activity+json' })
    vote = lambda do |sender, tag, target = status|
      body = { '@context' => 'https://www.w3.org/ns/activitystreams', 'id' => "#{sender.uri}/likes/#{target.id}", 'type' => 'EmojiReact',
               'actor' => sender.uri, 'object' => ActivityPub::TagManager.instance.uri_for(target), 'content' => ':cat:', 'tag' => [tag] }
      ActivityPub::ProcessActivityService.new.call(body.to_json, sender)
    end

    vote.call(actor, tags.first)
    second = Fabricate(:account, domain: 'second.example', protocol: :activitypub, uri: "#{origin}/users/second")
    vote.call(second, tags.last)
    first = Fabricate(:account, domain: 'first.example', protocol: :activitypub, uri: "#{origin}/users/first")

    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').pluck('name', 'count', 'bytes')).to contain_exactly(
      ['cat@social.example', 1, files.join('emojo.png').size], ['cat@second.example', 1, files.join('mini-static.gif').size]
    )
    { 'cat@social.example' => actor, 'cat@second.example' => second }.each do |name, voter|
      get "#{named(name)}/accounts", headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([voter.id.to_s])
    end
    vote.call(first, tags.first)
    vote.call(first, tags.first)
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').pluck('name', 'count')).to contain_exactly(['cat@social.example', 1], ['cat@first.example', 1], ['cat@second.example', 1])
    get "#{named('cat@first.example')}/accounts", headers: headers
    expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([first.id.to_s])

    Wxw::RemoteEmojiImage.from_tag(first, tags.last)
    get "#{named('cat@first.example')}/accounts", params: { merged: 'true' }, headers: headers
    expect(response.parsed_body.fetch('accounts').pluck('id')).to contain_exactly(first.id.to_s, second.id.to_s)
    get path, headers: headers
    updated = response.parsed_body.fetch('reactions').find { |r| r['name'] == 'cat@first.example' }
    expect(updated).to include('count' => 1, 'bytes' => files.join('mini-static.gif').size)
  end

  it 'accepts an enabled unlisted shortcode, then keeps its roster and withdrawal when disabled or deleted' do
    emoji = Fabricate(:custom_emoji, shortcode: 'quiet', visible_in_picker: false)
    get '/api/v1/custom_emojis', headers: headers
    expect(response.parsed_body.pluck('shortcode')).not_to include('quiet')
    put named('quiet'), headers: headers
    expect(response).to have_http_status(:success)

    get path, headers: headers
    row = response.parsed_body.fetch('reactions').sole
    expect(row).to include('name' => 'quiet', 'count' => 1, 'url' => be_present, 'me' => true)
    expect(row).not_to have_key('reactable')

    emoji.update!(disabled: true)
    get "#{named('quiet')}/accounts", headers: headers
    expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([user.account_id.to_s])
    put named('quiet'), headers: headers
    expect(response).to have_http_status(422)

    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').sole).to eq('name' => 'quiet', 'count' => 1, 'me' => true, 'reactable' => false)
    expect(response.parsed_body.fetch('reactions').sole.keys.last(2)).to eq(%w(me reactable))
    emoji.destroy!
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').sole.fetch('reactable')).to be(false)
    delete named('quiet'), headers: headers
    expect(response).to have_http_status(:success)
    expect(status.favourites.reload).to be_empty
  end

  it 'renews restricted reader sets only from authorized summaries, including standard status responses' do
    owner = Fabricate(:user).account
    follower_post = Fabricate(:status, account: owner, visibility: :private)
    direct = Fabricate(:status, account: owner, visibility: :direct)
    Fabricate(:mention, account: user.account, status: direct)
    user.account.follow!(owner)
    hidden = Fabricate(:status, account: owner, visibility: :direct)
    keys = [follower_post, direct, hidden, status].map { |s| "wxw:reactions:readers:#{s.id}" }
    get "/api/v1/statuses/#{follower_post.id}", headers: headers
    expect(response).to have_http_status(:success)
    RedisConnection.with do |redis|
      expect(redis.zrange(keys[0], 0, -1)).to eq([user.account_id.to_s])
      expect(redis.ttl(keys[0])).to be_between(3590, 3600)
      redis.del(keys[0])
    end
    get "/api/v1/wxw/statuses/#{direct.id}/reactions", headers: headers
    expect(response).to have_http_status(:success)
    get "/api/v1/wxw/statuses/#{hidden.id}/reactions", headers: headers
    expect(response).to have_http_status(:not_found)
    post '/api/v1/wxw/statuses/reactions', params: [follower_post, direct, hidden, status].map { |s| s.id.to_s }, headers: headers, as: :json
    expect(response.parsed_body.keys).to contain_exactly(*[follower_post, direct, status].map { |s| s.id.to_s })
    RedisConnection.with do |redis|
      expect(keys.first(2).map { |key| redis.zrange(key, 0, -1) }).to eq([[user.account_id.to_s]] * 2)
      expect(redis.exists(*keys.last(2))).to eq(0)
      redis.del(*keys)
    end
  end

  it 'includes the reaction snapshot in public and hashtag status events and scopes the selection to the personal feed' do
    status.tags << Fabricate(:tag, name: 'streamtest')
    allow(redis).to receive(:publish)
    FanOutOnWriteService.new.call(status)

    %w(timeline:public timeline:hashtag:streamtest).each do |channel|
      expect(redis).to have_received(:publish).with(channel, match_json_values(
        event: 'update', payload: include(id: status.id.to_s, wxw_reactions: [], wxw_reaction_seq: /\A\d+\z/)
      ))
    end

    Wxw::StatusReactionService.new.set(user.account, status, '🎉')
    FanOutOnWriteService.new.call(status.reload, update: true)
    PushUpdateWorker.new.perform(user.account_id, status.id)
    row = { name: '🎉', count: 1 }
    expect(redis).to have_received(:publish).with('timeline:public', match_json_values(
      event: 'status.update', payload: include(wxw_reactions: [row], wxw_reaction_seq: /\A\d+\z/)
    ))
    expect(redis).to have_received(:publish).with("timeline:#{user.account_id}", match_json_values(
      event: 'update', payload: include(favourited: true, wxw_reactions: [row.merge(me: true)])
    ))
  end

  it 'records a restricted original from the personalized live timeline, including a cached summary' do
    owner = Fabricate(:user).account
    post = Fabricate(:status, account: owner, visibility: :private)
    user.account.follow!(owner)
    key = "wxw:reactions:readers:#{post.id}"
    Wxw::StatusReactionService.new.set(user.account, post, '👍')
    Rails.cache.write("fan-out/#{post.id}", InlineRenderer.render(post, nil, :status))
    expect(RedisConnection.with { |r| r.exists?(key) }).to be(false)
    payload = StatusCacheHydrator.new(post).hydrate(user.account)
    expect(payload[:wxw_reactions].sole).to include(name: '👍', me: true)
    expect(RedisConnection.with { |r| r.zrange(key, 0, -1) }).to eq([user.account_id.to_s])
    stranger = Fabricate(:user)
    expect(StatusCacheHydrator.new(post).hydrate(stranger.account)).not_to have_key(:wxw_reactions)
    expect(RedisConnection.with { |r| r.zrange(key, 0, -1) }).to eq([user.account_id.to_s])
  end

  it 'renews only the reader of the authorized summary and removes expired readers on the next read' do
    other = Fabricate(:user)
    restricted = Fabricate(:status, account: status.account, visibility: :private)
    [user, other].each { |u| u.account.follow!(status.account) }
    other_token = Fabricate(:accessible_access_token, resource_owner_id: other.id, scopes: 'read')
    key = "wxw:reactions:readers:#{restricted.id}"
    url = "/api/v1/wxw/statuses/#{restricted.id}/reactions"
    get url, headers: headers
    RedisConnection.with { |r| r.zadd(key, r.time.first.to_i + 10, user.account_id.to_s) }
    get url, headers: { 'Authorization' => "Bearer #{other_token.token}" }
    RedisConnection.with do |r|
      expect(r.zscore(key, other.account_id.to_s) - r.zscore(key, user.account_id.to_s)).to be >= 3585
      r.zadd(key, r.time.first.to_i, other.account_id.to_s)
    end
    get url, headers: headers
    RedisConnection.with do |r|
      expect(r.zscore(key, user.account_id.to_s) - r.time.first.to_i).to be_between(3595, 3600)
      expect(r.zscore(key, other.account_id.to_s)).to be_nil
      r.del(key)
    end
  end

  it 'returns committed counts and selection from the standard unfavourite endpoint' do
    Wxw::StatusReactionService.new.set(Fabricate(:user).account, status, '🎉')
    put named('🎉'), headers: headers
    2.times do
      post "/api/v1/statuses/#{status.id}/unfavourite", headers: headers
      expect(response).to have_http_status(:success)
      expect(response.parsed_body).to include('favourites_count' => 1, 'favourited' => false)
      expect(response.parsed_body.fetch('wxw_reactions')).to eq([{ 'name' => '🎉', 'count' => 1 }])
    end
  end

  it 'omits summaries on shallow quotes and refreshes cached boosts for each reader' do
    voter = Fabricate(:user).account
    quote = Fabricate(:status, account: voter)
    Quote.create!(status: quote, quoted_status: status, state: :accepted)
    boost = Fabricate(:status, account: voter, reblog: status)
    Rails.cache.write("fan-out/#{boost.id}", InlineRenderer.render(boost, nil, :status))
    Rails.cache.write("fan-out/#{status.id}", InlineRenderer.render(status, nil, :status))
    Wxw::StatusReactionService.new.set(voter, status, '🎉')

    keys = %i(wxw_reactions wxw_reaction_seq wxw_legacy_favourite)
    expect(StatusCacheHydrator.new(quote.reload).hydrate(user.account).dig(:quote, :quoted_status).keys & keys).to be_empty
    expect(StatusCacheHydrator.new(boost.reload).hydrate(user.account).keys & keys).to be_empty
    expect(StatusCacheHydrator.new(boost.reload).hydrate(user.account).dig(:reblog, :wxw_reactions)).to eq([{ name: '🎉', count: 1 }])
    expect(StatusCacheHydrator.new(boost.reload).hydrate(voter).dig(:reblog, :wxw_reactions)).to eq([{ name: '🎉', count: 1, me: true }])
    Wxw::StatusReactionService.new.remove(voter, status)
    expect(StatusCacheHydrator.new(boost.reload).hydrate(user.account).dig(:reblog, :wxw_reactions)).to be_empty
  end

  it 'publishes counts only for the explicit reaction on a switch from a native favourite and a withdrawal' do
    changes = []
    allow(Wxw::ReactionBroadcastWorker).to receive(:notify) do |_id, _account, rows|
      changes << rows.to_h { |name, _amount, count, _stamp, _emoji| [name, count] }
    end
    post "/api/v1/statuses/#{status.id}/favourite", headers: headers
    put named('🍮'), headers: headers
    delete named('🍮'), headers: headers
    expect(changes).to eq([{}, { '🍮' => 1 }, { '🍮' => 0 }])
  end

  it 'leaves old native favourites outside the reaction counts and can still withdraw them' do
    fav = Favourite.create!(account: user.account, status: status)
    post "/api/v1/statuses/#{status.id}/favourite", headers: headers
    expect(response.parsed_body).to include('wxw_reactions' => [], 'wxw_legacy_favourite' => true)
    expect(fav.reload.wxw_status_reaction).to be_nil
    get path, headers: headers
    expect(response.parsed_body).to include('reactions' => [], 'legacy_favourite' => true)
    delete named('❤️'), headers: headers
    expect(status.favourites.reload.sole).to eq(fav)
    post "/api/v1/statuses/#{status.id}/unfavourite", headers: headers
    expect(status.favourites.reload).to be_empty
    expect(Wxw::StatusReactionCount.where(status_id: status.id)).to be_empty
  end

  it 'retires bulk-deleted favourites and prunes only expired activity IDs' do
    service = Wxw::StatusReactionService.new
    fav = service.set(user.account, status, '🎉')
    old = fav.wxw_status_reaction
    service.set(user.account, status, '🍮')
    expect(old.reload.expires_at).to be_within(2.seconds).of(7.days.from_now)
    active = status.favourites.reload.sole.wxw_status_reaction
    Favourite.where(id: active.favourite_id).delete_all
    expect(active.reload).to have_attributes(favourite_id: nil, status_id: nil, payload: nil)
    expect(active.expires_at).to be_within(2.seconds).of(7.days.from_now)
    expect(Wxw::StatusReactionCount.where(status_id: status.id)).to be_empty
    late = service.set(user.account, status, '👍').wxw_status_reaction
    travel 8.days do
      Wxw::StatusReaction.prune_expired
      expect(Wxw::StatusReaction.where(id: [active.id, old.id])).to be_empty
      expect(late.reload.expires_at).to be_nil
    end
  end

  it 'adds, replaces and removes exactly one ordinary favourite' do
    put named('🍮'), headers: headers
    expect(response).to have_http_status(:success)
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions')).to include(include('name' => '🍮', 'me' => true, 'count' => 1))
    id = status.favourites.sole.id
    post "/api/v1/statuses/#{status.id}/favourite", headers: headers
    expect(response.parsed_body).to include('favourited' => true)
    expect(Wxw::StatusReaction.find_by!(favourite_id: id).name).to eq('🍮')
    put named('👍🏽'), headers: headers
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions')).to contain_exactly(include('name' => '👍🏽', 'count' => 1))
    expect(status.favourites.reload.sole.id).not_to eq(id)
    delete named('🍮'), headers: headers
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions')).to contain_exactly(include('name' => '👍🏽', 'me' => true))
    delete named('👍🏽'), headers: headers
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions')).to be_empty
    expect(status.favourites.reload).to be_empty
  end

  it 'replaces the local favourite notification only when a different emoji is selected' do
    allow(LocalNotificationWorker).to receive(:perform_async) { |*args| LocalNotificationWorker.new.perform(*args) }
    notices = status.account.notifications.where(type: :favourite, from_account: user.account)
    put named('🍮'), headers: headers
    first = notices.sole
    expect(first.activity_id).to eq(status.favourites.reload.sole.id)

    put named('🎉'), headers: headers
    replacement = notices.reload.sole
    expect(replacement.id).not_to eq(first.id)
    expect(replacement.activity_id).not_to eq(first.activity_id)
    expect(replacement.activity_id).to eq(status.favourites.reload.sole.id)
    expect(status.reload.favourites_count).to eq(1)

    put named('🎉'), headers: headers
    expect(notices.reload.sole.id).to eq(replacement.id)
    expect(LocalNotificationWorker).to have_received(:perform_async).with(status.account_id, replacement.activity_id, 'Favourite', 'favourite').once
  end

  it 'returns explicit reactions in arrival order across local and federated switches' do
    remote = Fabricate(:remote_account)
    target = ActivityPub::TagManager.instance.uri_for(status)
    receive = ->(id, emoji) { Wxw::StatusReactionService.new.receive(remote, status, "#{remote.uri}/likes/#{id}", emoji, [], target_uri: target) }
    start = Time.current
    travel_to(start) { put named('🎉'), headers: headers }
    travel_to(start + 1.second) { Wxw::StatusReactionService.new.set(Fabricate(:account), status, '❤️') }
    travel_to(start + 2.seconds) { receive.call(1, '🍮') }
    travel_to(start + 3.seconds) { put named('👍'), headers: headers }
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').pluck('name')).to eq %w(❤️ 🍮 👍)
    travel_to(start + 4.seconds) { receive.call(2, '✨') }
    travel_to(start + 5.seconds) { put named('👍'), headers: headers }
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').pluck('name')).to eq %w(❤️ 👍 ✨)
  end

  it 'includes explicit local and federated emoji in individual, grouped and inline notifications even with the bar hidden' do
    reader = Fabricate(:user)
    reader.settings['web.wxw_reaction_bar'] = 'never'
    reader.save!
    ordinary = Fabricate(:remote_account, domain: 'plain.example')
    remote = Fabricate(:remote_account)
    heart_sender = Fabricate(:remote_account)
    emoji = Fabricate(:custom_emoji, shortcode: 'wave', image: attachment_fixture('avatar.gif'))
    target = Fabricate(:status, account: reader.account)
    service = Wxw::StatusReactionService.new
    service.set(user.account, target, ':wave:')
    [[remote, '🎉'], [heart_sender, '❤️'], [ordinary, nil]].each do |actor, name|
      service.receive(actor, target, "#{actor.uri}/likes/1", name, [], target_uri: ActivityPub::TagManager.instance.uri_for(target))
    end
    target.favourites.order(:id).each do |favourite|
      notification = Notification.new(account: reader.account, type: :favourite, activity: favourite, from_account: favourite.account)
      notification.set_group_key!
      notification.save!
    end
    notices = reader.account.notifications.order(:id)
    token = Fabricate(:accessible_access_token, resource_owner_id: reader.id, scopes: 'read')
    auth = { 'Authorization' => "Bearer #{token.token}" }
    get '/api/v1/notifications', headers: auth
    expect(response).to have_http_status(:ok)
    by_actor = response.parsed_body.index_by { |n| n.dig('account', 'id') }
    art = by_actor.fetch(user.account_id.to_s).fetch('wxw_reaction')
    expect(art).to include('name' => emoji.shortcode, 'url' => end_with(emoji.image.url(:original)), 'static_url' => end_with(emoji.image.url(:static)), 'bytes' => emoji.image_file_size)
    expect(by_actor.fetch(remote.id.to_s).fetch('wxw_reaction')).to eq('name' => '🎉')
    expect(by_actor.fetch(heart_sender.id.to_s).fetch('wxw_reaction')).to eq('name' => '❤️')
    expect(by_actor.fetch(ordinary.id.to_s)).not_to have_key('wxw_reaction')
    get "/api/v1/notifications/#{notices.first.id}", headers: auth
    expect(response.parsed_body.fetch('wxw_reaction')).to eq(art)
    rendered = InlineRenderer.render(notices.first, reader.account, :notification)
    expect(rendered.deep_stringify_keys.fetch('wxw_reaction')).to eq(art)
    expect(Wxw::StatusReaction).to receive(:for_notifications).once.and_call_original
    get '/api/v2/notifications', params: { grouped_types: ['favourite'] }, headers: auth
    expect(response).to have_http_status(:ok)
    group = response.parsed_body.fetch('notification_groups').sole
    expect(group.fetch('sample_account_ids')).to contain_exactly(user.account_id.to_s, remote.id.to_s, heart_sender.id.to_s, ordinary.id.to_s)
    expect(group.fetch('wxw_reactions')).to eq(user.account_id.to_s => art, remote.id.to_s => { 'name' => '🎉' }, heart_sender.id.to_s => { 'name' => '❤️' })
  end

  it 'reads the visible favourite roster before notification cleanup, including actors outside the sample' do
    target = Fabricate(:status, account: user.account)
    actors = Array.new(12) { |i| Fabricate(:account, domain: i.in?([0, 11]) ? 'hidden.example' : nil) }
    notices = actors.map do |actor|
      favourite = Favourite.create!(account: actor, status: target)
      notification = Notification.new(account: user.account, type: :favourite, activity: favourite, from_account: actor)
      notification.set_group_key!
      notification.tap(&:save!)
    end
    user.account.block_domain!('hidden.example')
    user.account.block!(actors[1])
    user.account.mute!(actors[10], notifications: true)
    user.account.mute!(actors[9], notifications: false)

    endpoint = "/api/v2/notifications/#{notices.first.group_key}"
    get endpoint, headers: headers
    expect(response).to have_http_status(:ok)
    visible = actors[2..9].reverse.map { |actor| actor.id.to_s }
    expect(response.parsed_body.fetch('notification_groups').sole).to include(
      'sample_account_ids' => visible, 'notifications_count' => visible.size, 'most_recent_notification_id' => notices[9].id,
      'page_min_id' => notices[2].id.to_s, 'page_max_id' => notices[9].id.to_s,
      'latest_page_notification_at' => notices[9].created_at.iso8601(3)
    )
    expect(response.parsed_body.fetch('accounts').pluck('id')).to match_array(visible)
    get endpoint, params: { max_id: notices[8].id.to_s }, headers: headers
    expect(response.parsed_body.fetch('notification_groups').sole).to include(
      'sample_account_ids' => visible.drop(2), 'notifications_count' => 6, 'page_max_id' => notices[7].id.to_s
    )
    actors[2..9].each { |actor| user.account.block!(actor) }
    get endpoint, headers: headers
    expect(response).to have_http_status(:not_found)
    expect(user.account.notifications.by_group_key(notices.first.group_key).count).to eq(12)
  end

  it 'lists only explicit heart voters, including for the unqualified Unicode spelling, and protects private lists' do
    FavouriteService.new.call(Fabricate(:account), status)
    put named('❤️'), headers: headers
    post '/api/v1/wxw/statuses/reactions', params: [status.id.to_s], headers: headers, as: :json
    expect(response.parsed_body.fetch(status.id.to_s).fetch('reactions')).to eq([{ 'name' => '❤️', 'count' => 1, 'me' => true }])
    expect(status.reload.favourites_count).to eq(2)
    get "#{named('❤')}/accounts", headers: headers
    expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([user.account_id.to_s])
    expect(response.parsed_body).not_to have_key('count')
    expect(response.parsed_body.fetch('next_max_id')).to be_nil
    status.update!(visibility: :direct)
    get "#{named('❤')}/accounts"
    expect(response).to have_http_status(:not_found)
  end

  it 'keeps a newer reaction if a previously queued unfavourite arrives late' do
    put named('🍮'), headers: headers
    favourite = status.favourites.sole
    old = [favourite.id.to_s, favourite.wxw_status_reaction.activity_uri]
    put named('👍'), headers: headers
    UnfavouriteWorker.new.perform(user.account.id, status.id, old)
    expect(status.favourites.sole.wxw_status_reaction.name).to eq('👍')
    UnfavouriteWorker.new.perform(user.account.id, status.id)
    expect(status.favourites.reload).to be_empty
  end

  it 'embeds the same snapshot in the timeline, detail and batch, with private state scoped to the viewer' do
    user.account.follow!(status.account)
    put named('🍮'), headers: headers
    put named('🎉'), headers: headers
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    snapshot = response.parsed_body
    expect(snapshot).to include('reactions' => [{ 'name' => '🎉', 'count' => 1, 'me' => true }])
    expect(snapshot.keys).to eq(%w(reactions seq))
    expect(snapshot.fetch('seq')).to match(/\A\d+\z/)
    get path, headers: headers
    expect(response.parsed_body.except('seq')).to eq(snapshot.except('seq'))
    get "/api/v1/statuses/#{status.id}", headers: headers
    expect(response.parsed_body).to include('wxw_reactions' => snapshot.fetch('reactions'), 'wxw_reaction_seq' => match(/\A\d+\z/))
    expect(response.parsed_body).not_to have_key('wxw_legacy_favourite')
    get "/api/v1/accounts/#{status.account_id}/statuses", headers: headers
    expect(response.parsed_body).to include(include('wxw_reactions' => snapshot.fetch('reactions'), 'wxw_reaction_seq' => match(/\A\d+\z/)))
    private_post = Fabricate(:status, visibility: :direct)
    post '/api/v1/wxw/statuses/reactions', params: [status.id.to_s, private_post.id.to_s, '99'], as: :json
    expect(response.parsed_body.keys).to eq([status.id.to_s])
    shared = response.parsed_body.fetch(status.id.to_s)
    expect(shared).not_to have_key('own_reaction')
    expect(shared.fetch('reactions').sole).not_to have_key('me')
    expect(shared.fetch('reactions').sole).not_to have_key('accounts')
  end

  it 'returns only the nickname emojis from each reacting account’s own server' do
    local = Fabricate(:custom_emoji, shortcode: 'cat')
    remote = Fabricate(:custom_emoji, shortcode: 'cat', domain: 'peer.example')
    Fabricate(:custom_emoji, shortcode: 'other', domain: 'peer.example')
    peer = Fabricate(:account, domain: 'peer.example', display_name: ':cat::cat:', note: ':other:')
    user.account.update!(display_name: ':cat::cat: :missing:')
    [user.account, peer].each do |account|
      favourite = Fabricate(:favourite, account: account, status: status)
      Wxw::StatusReaction.create!(account: account, favourite: favourite, name: '🎉', activity_uri: SecureRandom.uuid)
    end

    get "#{named('🎉')}/accounts", headers: headers
    expect(response).to have_http_status(:success)
    actors = response.parsed_body.fetch('accounts').index_by { |row| row.fetch('id') }
    [[user.account, local], [peer, remote]].each do |account, emoji|
      image = REST::CustomEmojiSerializer.new(emoji)
      expect(actors.fetch(account.id.to_s)).to include(
        'display_name' => account.display_name,
        'emojis' => [{ 'shortcode' => 'cat', 'url' => image.url, 'static_url' => image.static_url }]
      )
    end
  end

  it 'uses the whole federated name including periods, and paginates the matching accounts' do
    key = ':wide@emoji.peer.example:'
    people = [
      Fabricate(:account, avatar: attachment_fixture('avatar.gif')),
      Fabricate(:remote_account, domain: 'peer.example', avatar: attachment_fixture('avatar.gif')),
    ]
    people.last.update!(is_cat: true) if people.last.respond_to?(:is_cat=)
    people.each do |account|
      favourite = Favourite.create!(account: account, status: status)
      Wxw::StatusReaction.create!(account: account, favourite: favourite, name: key, activity_uri: SecureRandom.uuid)
    end
    get "#{named(key[1...-1])}/accounts", params: { limit: 1 }
    page = response.parsed_body
    get "#{named(key[1...-1])}/accounts", params: { limit: 1, max_id: page.fetch('next_max_id') }
    fields = %w(id acct display_name avatar avatar_static)
    fields << 'is_cat' if people.last.respond_to?(:is_cat=)
    actor = page.fetch('accounts').sole
    expect(actor.keys).to match_array(fields)
    actors = page.fetch('accounts') + response.parsed_body.fetch('accounts')
    expect(actors.pluck('id')).to match_array(people.map { |account| account.id.to_s })
    people.each do |account|
      row = actors.find { |entry| entry.fetch('id') == account.id.to_s }
      expect(row.fetch('avatar')).to end_with(account.avatar_original_url)
      expect(row.fetch('avatar_static')).to end_with(account.avatar_static_url)
      expect(row.fetch('avatar')).not_to eq(row.fetch('avatar_static'))
    end
    expect(actor['is_cat']).to be(true) if people.last.respond_to?(:is_cat=)
    expect(page).not_to have_key('count')
    expect(response.parsed_body).not_to have_key('count')
    expect(response.parsed_body.fetch('next_max_id')).to be_nil
  end

  it 'resolves ordinary likes and explicit hearts on a boost to one native favourite on the original' do
    boost = Fabricate(:status, reblog: status, account: Fabricate(:account))
    post "/api/v1/statuses/#{status.id}/favourite", headers: headers
    expect(response.parsed_body).to include('favourites_count' => 1, 'favourited' => true, 'wxw_reactions' => [], 'wxw_legacy_favourite' => true)
    get "/api/v1/wxw/statuses/#{boost.id}/reactions", headers: headers
    first = response.parsed_body
    expect(first).to include('reactions' => [], 'legacy_favourite' => true)
    post '/api/v1/wxw/statuses/reactions', params: [boost.id.to_s, status.id.to_s], as: :json, headers: headers
    expect(response.parsed_body.fetch(status.id.to_s).except('seq')).to eq(first.except('seq'))
    put named('❤'), headers: headers
    put named('❤️'), headers: headers
    get "/api/v1/statuses/#{status.id}", headers: headers
    expect(response.parsed_body).to include('favourites_count' => 1, 'favourited' => true, 'wxw_reactions' => [{ 'name' => '❤️', 'count' => 1, 'me' => true }])
    expect(response.parsed_body).not_to have_key('wxw_legacy_favourite')
    UnfavouriteWorker.new.perform(user.account.id, status.id)
    get path, headers: headers
    expect(response.parsed_body).to include('reactions' => [])
  end

  it 'applies the batch limit and the read scope to the POST query' do
    batch = '/api/v1/wxw/statuses/reactions'
    post batch, params: (1..101).map(&:to_s), as: :json
    expect(response).to have_http_status(422)
    post batch, params: [], as: :json
    expect(response.parsed_body).to eq({})
    post batch, params: { ids: [status.id.to_s] }, as: :json
    expect(response).to have_http_status(:bad_request)
    post batch, params: { _json: [status.id.to_s] }, as: :json
    expect(response).to have_http_status(:bad_request)
    post batch, params: ['9223372036854775808'], as: :json
    expect(response).to have_http_status(422)
    read_token = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:statuses')
    read_headers = { 'Authorization' => "Bearer #{read_token.token}" }
    post batch, params: [status.id.to_s], as: :json, headers: read_headers
    expect(response.parsed_body.fetch(status.id.to_s).fetch('reactions')).to be_empty
    put named('🎉'), headers: read_headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'renders custom artwork independently of the enabled groups' do
    emoji = Fabricate(:custom_emoji)
    put named(emoji.shortcode), headers: headers
    expect(response.parsed_body).to eq({})
    get path, headers: headers
    expect(response.parsed_body.fetch('reactions').sole).to include('name' => emoji.shortcode, 'url' => be_present, 'static_url' => be_present)
  end

  context 'when a remote reaction has a local counterpart' do
    let(:local) { Fabricate(:custom_emoji, shortcode: 'cat', image: attachment_fixture('mini-static.gif')) }
    let(:peer) { Fabricate(:remote_account, domain: 'peer.example') }
    let(:remote) { Fabricate(:custom_emoji, shortcode: 'cat', domain: peer.domain, image: attachment_fixture('mini-static.gif')) }
    let(:source) { "cat@#{peer.domain}" }

    def react(actor)
      Wxw::StatusReactionService.new.receive(actor, status, "#{actor.uri}/likes/1", ':cat:', [],
                                             target_uri: ActivityPub::TagManager.instance.uri_for(status))
    end

    before do
      local
      remote
      react(peer)
    end

    it 'keeps the first vote order and uses a later active image after the remote cache was recreated' do
      uri = "https://#{peer.domain}/emojis/cat"
      remote.update!(uri: uri)
      Wxw::StatusReactionService.new.receive(peer, status, "#{peer.uri}/likes/2", ':cat:', [], target_uri: ActivityPub::TagManager.instance.uri_for(status))
      first = status.favourites.find_by!(account: peer)
      Wxw::StatusReactionService.new.set(Fabricate(:user).account, status, '🎉')
      remote.destroy!
      expect(first.wxw_status_reaction.custom_emoji_id).to be_nil
      restored = Fabricate(:custom_emoji, shortcode: 'cat', domain: peer.domain, uri: uri, image: attachment_fixture('mini-static.gif'))
      other = Fabricate(:remote_account, domain: peer.domain)
      react(other)

      get path, headers: headers
      rows = response.parsed_body.fetch('reactions')
      expect(rows.pluck('name')).to eq([source, '🎉'])
      expect(rows.first).to include('count' => 2, 'bytes' => restored.image_file_size, 'url' => end_with(restored.image.url))
      changed = Wxw::StatusReactionCount.for_broadcast(status.id.to_s => [[source, '123']])
      expect(changed.sole.values_at(2, 3)).to eq([source, 2])
      expect(Wxw::StatusReaction.assets_for([source]).fetch(source)[:url]).to end_with(restored.image.url)
      notification = Notification.new(type: :favourite, activity: first, from_account: peer, account: status.account)
      expect(Wxw::StatusReaction.for_notifications([notification]).dig(status.id, peer.id.to_s, :url)).to end_with(restored.image.url)
      put named(source), headers: headers
      expect(response).to have_http_status(:success)
      get "#{named('cat')}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to contain_exactly(peer.id.to_s, other.id.to_s, user.account_id.to_s)
      Wxw::StatusReactionService.new.remove(other, status)
      changed = Wxw::StatusReactionCount.for_broadcast(status.id.to_s => [[source, '124']])
      expect(changed.find { |r| r[2] == source }[3]).to eq(1)
      get path, headers: headers
      expect(response.parsed_body.fetch('reactions').find { |row| row['name'] == source })
        .to include('count' => 1, 'url' => end_with(restored.image.url))
    end

    it 'matches equal byte lengths even with different artwork and federates the local emoji' do
      bytes = Rails.root.join('spec/fixtures/files/mini-static.gif').binread
      # Change a palette entry without changing the size of the GIF.
      bytes.setbyte(13, bytes.getbyte(13) ^ 255)
      Tempfile.create(['cat', '.gif']) do |file|
        file.binmode
        file.write(bytes)
        file.rewind
        remote.update!(image: file)
      end
      expect(remote.image_file_size).to eq local.image_file_size
      get path, headers: headers
      row = response.parsed_body.fetch('reactions').sole
      expect(row).to include('name' => source, 'bytes' => remote.image_file_size, 'reactable' => true)
      expect(row.keys).to eq %w(name count url static_url bytes reactable)
      selected = Wxw::StatusReaction.snapshots([status.id], peer.id).fetch(status.id).fetch(:reactions).sole
      expect(selected.keys).to eq %i(name count url static_url bytes me reactable)
      post '/api/v1/wxw/statuses/reactions', params: [status.id.to_s], headers: headers, as: :json
      expect(response.parsed_body.dig(status.id.to_s, 'reactions')).to eq([row])
      get "/api/v1/statuses/#{status.id}", headers: headers
      expect(response.parsed_body.fetch('wxw_reactions')).to eq([row])

      put named(source), headers: headers
      expect(response).to have_http_status(:success)
      vote = status.favourites.find_by!(account: user.account).wxw_status_reaction
      expect(vote).to have_attributes(name: ':cat:', custom_emoji_id: local.id)
      expect(vote.payload).to include('type' => 'Like', 'content' => ':cat:')
      expect(vote.payload.fetch('tag').sole.dig('icon', 'url')).to eq(Wxw::StatusReaction.asset(local)[:url])
      put named(source), headers: headers
      get path, headers: headers
      rows = response.parsed_body.fetch('reactions')
      expect(rows).to contain_exactly(row, include('name' => 'cat', 'count' => 1, 'me' => true))
      expect(rows.find { |item| item['me'] }.keys).to eq %w(name count url static_url bytes me)
      delete named('cat'), headers: headers
      expect(status.favourites.reload.pluck(:account_id)).to eq([peer.id])
    end

    it 'lets an unlisted local match be sent and shows both sources in the merged roster' do
      local.update!(visible_in_picker: false)
      get path, headers: headers
      expect(response.parsed_body.fetch('reactions').sole).to include('name' => source, 'reactable' => true)
      put named(source), headers: headers
      expect(response).to have_http_status(:success)
      expect(status.favourites.find_by!(account: user.account).wxw_status_reaction.custom_emoji_id).to eq(local.id)
      get "#{named('cat')}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to contain_exactly(user.account_id.to_s, peer.id.to_s)
    end

    it 'rechecks current sizes, local availability, media blocks and presence on the original post before writing' do
      put named('🎉'), headers: headers
      [{ image_file_size: nil }, { image_file_size: 0 }, { image_file_size: remote.image_file_size + 1 },
       { disabled: true }, { shortcode: 'other_cat' }].each do |attributes|
        original = local.attributes.slice(*attributes.keys.map(&:to_s))
        local.update_columns(attributes)
        get path, headers: headers
        expect(response.parsed_body.fetch('reactions').find { |r| r['name'] == source }).not_to have_key('reactable')
        put named(source), headers: headers
        expect(response.status).to eq(422)
        local.update_columns(original)
      end
      other = Fabricate(:status)
      put "/api/v1/wxw/statuses/#{other.id}/reactions/#{source}", headers: headers
      expect(response.status).to eq(422)
      remote.update!(disabled: true)
      put named(source), headers: headers
      expect(response.status).to eq(422)
      remote.update!(disabled: false)
      Fabricate(:domain_block, domain: peer.domain, severity: :silence, reject_media: true)
      get path, headers: headers
      expect(response.parsed_body.fetch('reactions')).to include({ 'name' => source, 'count' => 1 })
      put named(source), headers: headers
      expect(response.status).to eq(422)
      expect(status.favourites.find_by!(account: user.account).wxw_status_reaction.name).to eq('🎉')
    end

    it 'paginates eligible sources together and applies the same account exclusions as an individual source' do
      second = Fabricate(:remote_account, domain: 'second.example')
      different = Fabricate(:remote_account, domain: 'different.example')
      Fabricate(:custom_emoji, shortcode: 'cat', domain: second.domain, image: attachment_fixture('mini-static.gif'))
      Fabricate(:custom_emoji, shortcode: 'cat', domain: different.domain)
      react(second)
      react(different)
      put named(source), headers: headers
      get "#{named('cat')}/accounts", params: { merged: 'true', limit: 2 }, headers: headers
      first = response.parsed_body
      expect(first.fetch('accounts').size).to eq(2)
      get "#{named('cat')}/accounts", params: { merged: 'true', limit: 2, max_id: first.fetch('next_max_id') }, headers: headers
      expect((first.fetch('accounts') + response.parsed_body.fetch('accounts')).pluck('id')).to contain_exactly(*[user.account_id, peer.id, second.id].map(&:to_s))
      expect(response.parsed_body['next_max_id']).to be_nil
      get "#{named(source)}/accounts", headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([peer.id.to_s])
      user.account.block!(second)
      get "#{named('cat')}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to contain_exactly(user.account_id.to_s, peer.id.to_s)
    end

    it 'paginates a remote-only size group without making it reactable' do
      local.destroy!
      second = Fabricate(:remote_account, domain: 'second.example')
      different = Fabricate(:remote_account, domain: 'different.example')
      second_name = "cat@#{second.domain}"
      small = Fabricate(:custom_emoji, shortcode: 'cat', domain: second.domain, image: attachment_fixture('mini-static.gif'))
      Fabricate(:custom_emoji, shortcode: 'cat', domain: different.domain)
      react(second)
      react(different)
      get path, headers: headers
      rows = response.parsed_body.fetch('reactions')
      expect(rows.pluck('name')).to eq([source, second_name, "cat@#{different.domain}"])
      expect(rows.first(2).pluck('bytes')).to eq([remote.image_file_size, small.image_file_size])
      expect(rows).not_to include(have_key('reactable'))
      put named(source), headers: headers
      expect(response).to have_http_status(422)

      get "#{named(source)}/accounts", params: { merged: 'true', limit: 1 }, headers: headers
      first = response.parsed_body
      get "#{named(source)}/accounts", params: { merged: 'true', limit: 1, max_id: first.fetch('next_max_id') }, headers: headers
      expect((first.fetch('accounts') + response.parsed_body.fetch('accounts')).pluck('id')).to contain_exactly(peer.id.to_s, second.id.to_s)
      expect(response.parsed_body['next_max_id']).to be_nil
      get "#{named(source)}/accounts", headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([peer.id.to_s])

      [nil, 0].each do |size|
        small.update_column(:image_file_size, size)
        get path, headers: headers
        row = response.parsed_body.fetch('reactions').find { |item| item['name'] == second_name }
        expect(row).to match('name' => second_name, 'count' => 1, 'url' => be_present, 'static_url' => be_present)
      end
      get "#{named(source)}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([peer.id.to_s])
      get "#{named(second_name)}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([second.id.to_s])

      small.update_column(:image_file_size, remote.image_file_size)
      Fabricate(:domain_block, domain: second.domain, severity: :silence, reject_media: true)
      get "#{named(source)}/accounts", params: { merged: 'true' }, headers: headers
      expect(response.parsed_body.fetch('accounts').pluck('id')).to eq([peer.id.to_s])
    end

    it 'reads the same size group across pages after its first source withdraws' do
      bytes = remote.image_file_size
      local.update_column(:image_file_size, bytes + 1)
      put named('cat'), headers: headers
      second = Fabricate(:remote_account, domain: 'second.example')
      third = Fabricate(:remote_account, domain: second.domain)
      blocked = Fabricate(:remote_account, domain: second.domain)
      Fabricate(:custom_emoji, shortcode: 'cat', domain: second.domain, image: attachment_fixture('mini-static.gif'))
      [second, third, blocked].each { |actor| react(actor) }
      user.account.block!(blocked)
      Wxw::StatusReactionService.new.undo(peer, "#{peer.uri}/likes/1", status)

      accounts = "#{named('cat')}/accounts"
      params = { merged: 'true', bytes: bytes, limit: 1 }
      get accounts, params: params, headers: headers
      first = response.parsed_body
      expect(first.fetch('next_max_id')).to be_present
      get accounts, params: params.merge(max_id: first.fetch('next_max_id')), headers: headers
      expect((first.fetch('accounts') + response.parsed_body.fetch('accounts')).pluck('id')).to contain_exactly(second.id.to_s, third.id.to_s)
      expect(response.parsed_body.fetch('next_max_id')).to be_nil

      Fabricate(:domain_block, domain: second.domain, severity: :silence, reject_media: true)
      get accounts, params: params, headers: headers
      expect(response.parsed_body.fetch('accounts')).to be_empty
      [second, third, blocked].each { |actor| Wxw::StatusReactionService.new.undo(actor, "#{actor.uri}/likes/1", status) }
      get accounts, params: params, headers: headers
      expect(response.parsed_body.fetch('accounts')).to be_empty
      get accounts, params: params.merge(bytes: 'unknown'), headers: headers
      expect(response).to have_http_status(422)
    end
  end

  it 'creates a dedicated palette only from the settings button and keeps an intentionally empty palette' do
    get '/api/v1/wxw/emoji/reactions', headers: headers
    expect(response.parsed_body).to eq(%w(👍 ❤️ 😆 🤔 😮 🎉 💢 😥 😇 🍮).map { |name| { 'name' => name } })
    expect(Wxw::EmojiPack.where(user: user)).to be_empty
    2.times { post '/api/v1/wxw/emoji/reactions', headers: headers }
    tray = Wxw::EmojiPack.where(user: user).sole
    expect(response.parsed_body['edit_url']).to eq(search_settings_preferences_emoji_packs_path(pack_id: tray.id))
    sign_in user
    patch settings_preferences_emoji_favorite_path(tray), params: { wxw_emoji_pack: { name: 'My palette' } }
    expect(tray.reload.name).to eq 'My palette'
    post apply_settings_preferences_emoji_favorites_path, params: { target_pack_id: tray.id, operation: 'remove', native: ['👍'] }
    get '/api/v1/wxw/emoji/reactions', headers: headers
    expect(response.parsed_body.pluck('name')).to eq %w(❤️ 😆 🤔 😮 🎉 💢 😥 😇 🍮)
    post apply_settings_preferences_emoji_favorites_path, params: { target_pack_id: tray.id, operation: 'remove', native: response.parsed_body.pluck('name') }
    expect(Wxw::EmojiPack.selection_for(user)).not_to include(tray)
    get '/api/v1/wxw/emoji/reactions', headers: headers
    expect(response.parsed_body).to be_empty
    empty_tag = response.headers.fetch('ETag')
    post batch_settings_preferences_emoji_favorites_path, params: { delete: '1', pack_ids: [tray.id.to_s] }
    get '/api/v1/wxw/emoji/reactions', headers: headers.merge('If-None-Match' => empty_tag)
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck('name')).to eq %w(👍 ❤️ 😆 🤔 😮 🎉 💢 😥 😇 🍮)
    expect(Wxw::EmojiPack.where(user: user, role: :reaction)).to be_empty
  end

  it 'validates the private palette against its visible items, order and owner' do
    palette = '/api/v1/wxw/emoji/reactions'
    get palette, headers: headers
    etag = response.headers.fetch('ETag')
    expect(response.headers.fetch('Cache-Control')).to include('private', 'must-revalidate')
    expect(response.headers.fetch('Cache-Control')).not_to include('no-store')
    vary = response.headers.fetch('Vary').split(/,\s*/)
    expect(vary).to include('Authorization')
    expect(vary).not_to include('Cookie')
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response).to have_http_status(304)
    expect(response.body).to be_empty
    expect(response.headers.fetch('Cache-Control')).to include('private', 'must-revalidate')

    signed_in = Fabricate(:user)
    other = Fabricate(:accessible_access_token, resource_owner_id: signed_in.id, scopes: 'read')
    get palette, headers: { 'Authorization' => "Bearer #{other.token}", 'If-None-Match' => etag }
    expect(response).to have_http_status(200)
    expect(response.headers.fetch('ETag')).not_to eq(etag)
    get palette, headers: { 'If-None-Match' => etag }
    expect(response).to have_http_status(401)
    expect(response.headers.fetch('Cache-Control')).to include('no-store')

    sign_in signed_in
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response).to have_http_status(304)

    emoji = Fabricate(:custom_emoji)
    tray = Wxw::EmojiPack.create!(user: user, name: 'Tray', role: :reaction)
    tray.add_tray_members!([emoji.id, '🍮'])
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response.parsed_body.pluck('name')).to eq([emoji.shortcode, '🍮'])
    expect(response.parsed_body.first).to include('url' => be_present, 'bytes' => emoji.image_file_size)
    etag = response.headers.fetch('ETag')
    emoji.update_column(:image_file_size, nil)
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response).to have_http_status(200)
    expect(response.parsed_body.first).to match('name' => emoji.shortcode, 'url' => be_present, 'static_url' => be_present)
    etag = response.headers.fetch('ETag')
    tray.reorder_members!(['🍮', emoji.id.to_s])
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response.parsed_body.pluck('name')).to eq(['🍮', emoji.shortcode])
    etag = response.headers.fetch('ETag')
    previous_url = response.parsed_body.last.fetch('url')
    emoji.update!(image_file_name: 'new-art.png')
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response.parsed_body.last.fetch('url')).not_to eq(previous_url)
    etag = response.headers.fetch('ETag')
    emoji.update!(disabled: true)
    get palette, headers: headers.merge('If-None-Match' => etag)
    expect(response.parsed_body).to eq([{ 'name' => '🍮' }])
  end
end
