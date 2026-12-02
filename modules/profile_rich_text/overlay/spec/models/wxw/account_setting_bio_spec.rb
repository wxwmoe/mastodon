# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::AccountSetting do
  it 'rejects unsupported MIME and storage values on a local profile' do
    account = Fabricate(:account)
    expect { account.wxw_content_type = 'markdown' }.to raise_error(ArgumentError, 'Invalid content type')
    account.wxw_note_settings = { 'format' => 'unsupported' }
    expect(account).not_to be_valid
    expect(account.errors.of_kind?(:note, :inclusion)).to be(true)
  end

  it 'reads an ordinary remote summary as HTML' do
    account = Fabricate(:account, domain: 'peer.example', note: '<p>Hello</p>')
    expect(account.wxw_content_type).to eq('text/html')
  end

  it 'allows an absent bio, new format names and format-specific metadata' do
    account = Fabricate(:account)
    described_class.write_key(account.id, 'is_cat', true)
    bio = { 'format' => 'unsupported', 'source' => 'original', 'summary_digest' => 'digest' }

    described_class.write_key(account.id, 'bio', bio)
    expect(described_class.find(account.id).settings).to eq('is_cat' => true, 'bio' => bio)

    described_class.write_key(account.id, 'bio', nil)
    expect(described_class.find(account.id).settings).to eq('is_cat' => true)
  end

  it 'rejects malformed bio and format values at the database boundary' do
    account = Fabricate(:account)
    invalid_formats = [nil, '', true, 1, [], {}]
    invalid_bios = [nil, 'markdown', false, 1, [], {}, { 'source' => 'text' }]

    (invalid_bios + invalid_formats.map { |format| { 'format' => format } }).each do |bio|
      expect do
        described_class.transaction(requires_new: true) do
          described_class.insert!({ account_id: account.id, settings: { 'bio' => bio } })
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /wxw_account_settings_bio/)
    end
  end
end
