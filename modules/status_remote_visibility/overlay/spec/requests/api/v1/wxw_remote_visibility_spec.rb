# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Remote visibility in /api/v1/statuses' do
  include_context 'with API authentication'

  let(:scopes) { 'read:statuses write:statuses' }

  before do
    user.update!(settings_attributes: { default_privacy: 'public', wxw_default_remote_privacy: 'private' })
  end

  %w(public unlisted private direct).each do |visibility|
    it "follows #{visibility.inspect} visibility when the request omits the remote field" do
      post '/api/v1/statuses', headers: headers, params: { status: 'Default remote audience', visibility: visibility }, as: :json

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:visibility]).to eq visibility
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
      expect(Status.find(response.parsed_body[:id]).wxw_status_setting).to be_nil
    end
  end

  [%w(unlisted public), %w(private public), %w(private unlisted), %w(direct public), %w(direct unlisted), %w(direct private)].each do |visibility, remote_visibility|
    it "safely follows #{visibility} when an API client requests wider #{remote_visibility}" do
      post '/api/v1/statuses', headers: headers, params: { status: 'Restricted API audience', visibility: visibility, wxw_remote_visibility: remote_visibility }, as: :json

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:visibility]).to eq visibility
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
      expect(Status.find(response.parsed_body[:id]).wxw_status_setting).to be_nil
    end
  end

  it 'normalizes scheduled parameters before storage and preserves the local visibility when publishing' do
    post '/api/v1/statuses', headers: headers, params: { status: 'Restricted scheduled audience', visibility: 'private', wxw_remote_visibility: 'public', scheduled_at: 1.hour.from_now.iso8601 }, as: :json

    expect(response).to have_http_status(200)
    scheduled_status = user.account.scheduled_statuses.find(response.parsed_body[:id])
    expect(scheduled_status.params).to include('visibility' => 'private', 'wxw_remote_visibility' => nil)

    PublishScheduledStatusWorker.new.perform(scheduled_status.id)
    expect(user.account.statuses.find_by!(text: 'Restricted scheduled audience')).to have_attributes(visibility: 'private', wxw_remote_visibility: nil)
  end

  it 'restricts old scheduled overrides and legacy user defaults on publication' do
    user.update!(settings_attributes: { default_privacy: 'private' })
    user.settings['wxw_default_remote_privacy'] = 'public'
    user.update_column(:settings, user.settings)
    scheduled_status = user.account.scheduled_statuses.create!(scheduled_at: 1.hour.from_now, params: { text: 'Legacy scheduled override', visibility: 'private', wxw_remote_visibility: 'public' })

    PublishScheduledStatusWorker.new.perform(scheduled_status.id)
    expect(user.account.statuses.find_by!(text: 'Legacy scheduled override')).to have_attributes(visibility: 'private', wxw_remote_visibility: nil)

    post '/api/v1/statuses', headers: headers, params: { status: 'Legacy default override' }, as: :json
    expect(response).to have_http_status(200)
    expect(response.parsed_body[:visibility]).to eq 'private'
    expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
  end

  it 'normalizes a public remote request after a silenced account is restricted to unlisted' do
    user.account.silence!

    post '/api/v1/statuses', headers: headers, params: { status: 'Silenced audience', visibility: 'public', wxw_remote_visibility: 'public' }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body[:visibility]).to eq 'unlisted'
    expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
  end

  it 'uses the account remote default when neither visibility is submitted' do
    post '/api/v1/statuses', headers: headers, params: { status: 'Account default audiences' }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(visibility: 'public', wxw_remote_visibility: 'private')
    expect(Status.find(response.parsed_body[:id]).wxw_status_setting.settings).to eq('remote_visibility' => 2)
  end

  it 'follows the native account default when neither visibility nor a remote default is present' do
    user.update!(settings_attributes: { default_privacy: 'private' })

    post '/api/v1/statuses', headers: headers, params: { status: 'Native default audience' }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body[:visibility]).to eq 'private'
    expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
    expect(Status.find(response.parsed_body[:id]).wxw_status_setting).to be_nil
  end

  it 'honors an explicit remote selection from the web composer, including mentions only' do
    post '/api/v1/statuses', headers: headers, params: { status: 'Explicit remote audience', visibility: 'public', wxw_remote_visibility: 'direct' }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(visibility: 'public', wxw_remote_visibility: 'direct')
    expect(Status.find(response.parsed_body[:id]).wxw_status_setting.settings).to eq('remote_visibility' => 3)
  end

  [nil, 'public'].each do |remote_visibility|
    it "suppresses the account default for an explicit #{remote_visibility.inspect}" do
      post '/api/v1/statuses', headers: headers, params: { status: 'Ordinary audience', wxw_remote_visibility: remote_visibility }, as: :json

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:visibility]).to eq 'public'
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
      expect(Status.find(response.parsed_body[:id]).wxw_status_setting).to be_nil
    end
  end

  it 'rejects invalid remote values without creating a status or override' do
    expect do
      post '/api/v1/statuses', headers: headers, params: { status: 'Invalid audience', wxw_remote_visibility: 'none' }
    end.to not_change(Status, :count).and not_change(WxwStatusSetting, :count)

    expect(response).to have_http_status(422)
  end

  context 'when replying' do
    let(:parent) { Fabricate(:status, visibility: :public, wxw_remote_visibility: :direct) }

    def post_reply(**options)
      post '/api/v1/statuses', headers: headers, params: { status: 'A reply', in_reply_to_id: parent.id }.merge(options), as: :json
      expect(response).to have_http_status(200)
    end

    it 'inherits the local parent audience and addresses only the new mentions' do
      old_reader = Fabricate(:account, protocol: :activitypub, domain: 'old.example', inbox_url: 'https://old.example/inbox')
      new_reader = Fabricate(:account, protocol: :activitypub, domain: 'new.example', inbox_url: 'https://new.example/inbox')
      parent.mentions.create!(account: old_reader)

      post_reply(visibility: 'public', status: "A reply @#{new_reader.acct}")

      expect(response.parsed_body).to include(visibility: 'public', wxw_remote_visibility: 'direct')
      reply = Status.find(response.parsed_body[:id])
      expect(StatusReachFinder.new(reply).inboxes).to contain_exactly(new_reader.inbox_url)
    end

    it 'inherits the audience of the original post when replying through a boost' do
      boost = ReblogService.new.call(user.account, parent)
      follower = Fabricate(:account, protocol: :activitypub, domain: 'follower.example', inbox_url: 'https://follower.example/inbox')
      follower.follow!(user.account)

      post_reply(visibility: 'public', in_reply_to_id: boost.id)

      reply = Status.find(response.parsed_body[:id])
      expect(reply).to have_attributes(in_reply_to_id: parent.id, wxw_remote_visibility: 'direct')
      expect(StatusReachFinder.new(reply).inboxes).to be_empty
    end

    it 'uses the stricter of the inherited audience and an applicable account default' do
      post_reply
      expect(response.parsed_body[:wxw_remote_visibility]).to eq 'direct'

      parent.update!(wxw_remote_visibility: 'unlisted')
      post_reply
      expect(response.parsed_body[:wxw_remote_visibility]).to eq 'private'
    end

    it 'uses the local audience of the reply when it is already more restrictive' do
      parent.update!(wxw_remote_visibility: 'unlisted')
      post_reply(visibility: 'private')

      expect(response.parsed_body[:visibility]).to eq 'private'
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
    end

    it 'honors an explicit remote choice, including following the local audience' do
      post_reply(visibility: 'public', wxw_remote_visibility: 'private')
      expect(response.parsed_body[:wxw_remote_visibility]).to eq 'private'

      post_reply(visibility: 'public', wxw_remote_visibility: nil)
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
    end

    it 'only inherits an override from the immediate parent' do
      child = Fabricate(:status, thread: parent, visibility: :public)
      post_reply(in_reply_to_id: child.id, visibility: 'public')
      expect(response.parsed_body).to_not have_key(:wxw_remote_visibility)
    end

    it 'keeps the ordinary default for a reply to a remote post' do
      remote_author = Fabricate(:account, domain: 'peer.example')
      remote_post = Fabricate(:status, account: remote_author, uri: 'https://peer.example/notes/1', visibility: :public)
      post_reply(in_reply_to_id: remote_post.id)
      expect(response.parsed_body[:wxw_remote_visibility]).to eq 'private'
    end

    it 'freezes the inherited audience when the reply is scheduled' do
      post_reply(visibility: 'public', scheduled_at: 1.hour.from_now.iso8601)
      scheduled = user.account.scheduled_statuses.find(response.parsed_body[:id])
      expect(scheduled.params).to include('wxw_remote_visibility' => 'direct')

      parent.update!(wxw_remote_visibility: nil)
      PublishScheduledStatusWorker.new.perform(scheduled.id)
      expect(user.account.statuses.find_by!(in_reply_to_id: parent.id).wxw_remote_visibility).to eq 'direct'
    end
  end

  context 'when quoting with mentions-only remote visibility' do
    let(:author) { Fabricate(:account, protocol: :activitypub, domain: 'quoted.example', inbox_url: 'https://quoted.example/inbox') }
    let(:quoted) { Fabricate(:status, account: author, uri: "#{author.uri}/notes/1", quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
    let(:parent) { Fabricate(:status, visibility: :public, wxw_remote_visibility: :direct) }

    def post_quote(target: quoted, **options)
      params = { quoted_status_id: target.id, status: 'A quote' }.merge(options)
      post '/api/v1/statuses', headers: headers, params: params, as: :json
    end

    it 'requires an explicit mention of the remote author on a reply that inherits its audience' do
      expect { post_quote(visibility: 'public', in_reply_to_id: parent.id) }.to_not change(user.account.statuses, :count)
      expect(response).to have_http_status(422)
      expect(response.parsed_body.fetch('error')).to include(I18n.t('statuses.errors.quoted_user_not_mentioned'))
    end

    it 'only accepts mentions retained by the mention service' do
      user.account.domain_blocks.create!(domain: author.domain)
      post_quote(visibility: 'public', wxw_remote_visibility: 'direct', status: "A quote @#{author.acct}")
      expect(response).to have_http_status(422)
      expect(response.parsed_body.fetch('error')).to include(I18n.t('statuses.errors.quoted_user_not_mentioned'))
    end

    it 'delivers a quote to the explicitly mentioned author when the remote audience is selected' do
      post_quote(visibility: 'public', wxw_remote_visibility: 'direct', status: "A quote @#{author.acct}")
      expect(response).to have_http_status(200)
      status = Status.find(response.parsed_body.fetch('id'))
      expect(status.quote.quoted_status).to eq(quoted)
      expect(StatusReachFinder.new(status).inboxes).to contain_exactly(author.inbox_url)
    end

    it 'checks explicit mentions both when scheduling a quote and when publishing it' do
      user.update!(settings_attributes: { wxw_default_remote_privacy: 'direct' })
      schedule = 1.hour.from_now.iso8601
      expect { post_quote(scheduled_at: schedule) }.to_not change(ScheduledStatus, :count)
      expect(response).to have_http_status(422)

      expect { post_quote(scheduled_at: schedule, status: "A quote @#{author.acct}") }.to_not change(Mention, :count)
      expect(response).to have_http_status(200)
      scheduled = user.account.scheduled_statuses.find(response.parsed_body.fetch('id'))
      expect(scheduled.params.fetch('wxw_remote_visibility')).to eq('direct')
      PublishScheduledStatusWorker.new.perform(scheduled.id)
      status = user.account.statuses.sole
      expect(status.active_mentions.pluck(:account_id)).to eq([author.id])
      expect(StatusReachFinder.new(status).inboxes).to contain_exactly(author.inbox_url)
    end

    it 'rechecks the mention if the author is blocked after scheduling' do
      post_quote(visibility: 'public', wxw_remote_visibility: 'direct', scheduled_at: 1.hour.from_now.iso8601, status: "A quote @#{author.acct}")
      expect(response).to have_http_status(200)
      scheduled = user.account.scheduled_statuses.find(response.parsed_body.fetch('id'))
      user.account.domain_blocks.create!(domain: author.domain)

      expect { PublishScheduledStatusWorker.new.perform(scheduled.id) }.to_not change(user.account.statuses, :count)
    end

    it 'allows a locally public quote of a local author without an explicit mention' do
      local_post = Fabricate(:status, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16)
      post_quote(target: local_post, visibility: 'public', in_reply_to_id: parent.id)
      expect(response).to have_http_status(200)
      status = Status.find(response.parsed_body.fetch('id'))
      expect(status.quote.quoted_status).to eq(local_post)
      expect(StatusReachFinder.new(status).inboxes).to be_empty
    end
  end

  it 'keeps both visibility values unchanged during native text editing and returns the override for redrafting' do
    status = Fabricate(:status, account: user.account, visibility: :public, wxw_remote_visibility: :private)

    put "/api/v1/statuses/#{status.id}", headers: headers, params: { status: 'Edited text', visibility: 'direct', wxw_remote_visibility: 'public' }

    expect(response).to have_http_status(200)
    expect(status.reload).to have_attributes(text: 'Edited text', visibility: 'public', wxw_remote_visibility: 'private')

    delete "/api/v1/statuses/#{status.id}", headers: headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(visibility: 'public', wxw_remote_visibility: 'private')
  end

  [nil, 'private'].each do |remote_visibility|
    it "returns the #{remote_visibility.inspect} remote override together with the editing source" do
      status = Fabricate(:status, account: user.account, visibility: :public, wxw_remote_visibility: remote_visibility)

      get "/api/v1/statuses/#{status.id}/source", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(text: status.text, wxw_remote_visibility: remote_visibility)
    end
  end

  it 'snapshots an omitted remote override across scheduled publication and changed defaults' do
    post '/api/v1/statuses', headers: headers, params: { status: 'Scheduled audience', visibility: 'public', scheduled_at: 1.hour.from_now.iso8601 }, as: :json

    expect(response).to have_http_status(200)
    scheduled_status = user.account.scheduled_statuses.find(response.parsed_body[:id])
    expect(scheduled_status.params).to include('visibility' => 'public', 'wxw_remote_visibility' => nil)
    expect(WxwStatusSetting.count).to eq 0

    user.update!(settings_attributes: { default_privacy: 'private', wxw_default_remote_privacy: 'unlisted' })
    PublishScheduledStatusWorker.new.perform(scheduled_status.id)
    published_status = user.account.statuses.find_by!(text: 'Scheduled audience')

    expect(published_status.visibility).to eq 'public'
    expect(published_status.wxw_remote_visibility).to be_nil
  end

  it 'keeps statuses scheduled before this feature on their original audience' do
    scheduled_status = user.account.scheduled_statuses.create!(scheduled_at: 1.hour.from_now, params: { text: 'Old scheduled audience', visibility: 'private' })
    user.update!(settings_attributes: { default_privacy: 'private', wxw_default_remote_privacy: 'public' })

    PublishScheduledStatusWorker.new.perform(scheduled_status.id)
    published_status = user.account.statuses.find_by!(text: 'Old scheduled audience')

    expect(published_status.visibility).to eq 'private'
    expect(published_status.wxw_remote_visibility).to be_nil
  end
end
