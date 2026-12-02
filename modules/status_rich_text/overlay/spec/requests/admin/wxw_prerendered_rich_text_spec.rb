# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Server-rendered rich text' do
  let(:admin) { Fabricate(:admin_user) }
  let(:html) { '<p><span style="color:red;position:fixed">Red</span> &amp; plain</p>' }
  let(:account) { Fabricate(:account, domain: 'remote.example', uri: 'https://remote.example/users/author', note: html) }

  before { sign_in(admin) }

  def expect_rich_content(selector, count: 1)
    expect(response).to have_http_status(:success)
    nodes = Nokogiri::HTML5(response.body).css(selector)
    expect(nodes.size).to eq count
    nodes.each do |node|
      expect(node.css('[style]')).to be_empty
      expect(node.css('[data-wxw-style]').map { |element| [element.text, element['data-wxw-style']] }).to eq [['Red', 'color: red;']]
      expect(node.text).to include('Red & plain')
    end
  end

  it 'renders filtered statuses with and without a content warning' do
    filter = Fabricate(:custom_filter, account: admin.account)
    ['', 'Spoilers'].each do |warning|
      status = Fabricate(:status, text: html, spoiler_text: warning, wxw_content_type: 'text/html')
      Fabricate(:custom_filter_status, custom_filter: filter, status: status)
    end

    get filter_statuses_path(filter)
    expect_rich_content('.batch-table .status__content', count: 2)
  end

  it 'renders the moderation previews with and without a content warning' do
    author = Fabricate(:account)
    ['', 'Spoilers'].each do |warning|
      Fabricate(:status, account: author, text: html, spoiler_text: warning, wxw_content_type: 'text/html')
    end

    get admin_account_statuses_path(author.id)
    expect_rich_content('.batch-table .status__content', count: 2)
  end

  it 'renders account biographies in the admin profile' do
    get admin_account_path(account.id)
    expect_rich_content('.admin-account-bio__content')
  end

  it 'renders a formatted field received from a remote actor' do
    actor = { 'id' => account.uri, 'type' => 'Person', 'preferredUsername' => account.username, 'inbox' => "#{account.uri}/inbox",
              'attachment' => [{ 'type' => 'PropertyValue', 'name' => 'Colour', 'value' => html }] }
    ActivityPub::ProcessAccountService.new.call(actor, account: account)
    expect(account.reload.fields.first.value).to eq html

    get admin_account_path(account.id)
    expect_rich_content('.admin-account-bio__fields dd')
  end

  it 'renders formatted options received in an ActivityPub Question' do
    question = { 'id' => "#{account.uri}/poll", 'type' => 'Question', 'attributedTo' => account.uri,
                 'to' => ['https://www.w3.org/ns/activitystreams#Public'], 'content' => 'Pick a colour',
                 'oneOf' => [{ 'type' => 'Note', 'name' => html }, { 'type' => 'Note', 'content' => 'Other' }] }
    activity = { 'type' => 'Create', 'actor' => account.uri, 'object' => question }
    ActivityPub::Activity::Create.new(activity, account, delivered_to_account_id: admin.account_id).perform
    status = Status.find_by!(uri: question['id'])
    expect(status.poll.options).to eq [html, 'Other']

    get admin_account_status_path(account.id, status.id)
    expect_rich_content('.poll li:first-child .poll__option__text')
  end

  it 'preserves literal markup in local fields and poll options' do
    author = admin.account
    literal = '<b style="color:red">Red</b>'
    author.update!(fields: [{ name: 'Colour', value: literal }])
    status = PostStatusService.new.call(author, text: 'Pick a colour', poll: { options: [literal, 'Other'], expires_in: 1.hour.to_i })

    get admin_account_path(author.id)
    field = Nokogiri::HTML5(response.body).at_css('.admin-account-bio__fields dd')
    expect(field.text.strip).to eq literal
    expect(field.element_children).to be_empty

    get admin_account_status_path(author.id, status.id)
    option = Nokogiri::HTML5(response.body).at_css('.poll li:first-child .poll__option__text')
    expect(option.text.strip).to eq literal
    expect(option.element_children).to be_empty
  end

  it 'renders account biographies in the report header' do
    get admin_report_path(Fabricate(:report, target_account: account))
    expect_rich_content('.account-card__bio')
  end
end
