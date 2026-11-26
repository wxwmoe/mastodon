# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Wxw::AccountSetting do
  it 'stores the cat flag only when enabled, in the same transaction as the profile' do
    account = Fabricate(:account)
    expect(described_class.where(account_id: account.id)).to_not exist

    expect { account.update!(is_cat: '1') }.to(change { account.reload.updated_at })
    expect(account).to be_is_cat
    expect(described_class.find(account.id).settings).to eq('is_cat' => true)

    Account.transaction do
      account.update!(is_cat: '0')
      expect(account).to_not be_is_cat
      raise ActiveRecord::Rollback
    end
    expect(account.reload).to be_is_cat
    expect { account.update!(is_cat: nil) }.to raise_error(ActiveRecord::RecordInvalid)
    expect(account.reload).to be_is_cat

    account.update!(is_cat: false)
    expect(described_class.where(account_id: account.id)).to_not exist
  end

  it 'preserves settings written by another feature after the account was loaded' do
    account = Fabricate(:account)
    account.is_cat = true
    described_class.write_key(account.id, 'another_setting', 1)
    account.save!
    expect(described_class.find(account.id).settings).to eq('is_cat' => true, 'another_setting' => 1)

    account.is_cat = false
    described_class.write_key(account.id, 'another_setting', 2)
    account.save!
    expect(described_class.find(account.id).settings).to eq('another_setting' => 2)
    expect(account.reload).to_not be_is_cat
  end

  it 'rejects empty settings and invalid cat flags at the database boundary' do
    account = Fabricate(:account)
    [{}, [], { is_cat: false }, { is_cat: 'true' }].each do |invalid|
      expect do
        described_class.transaction(requires_new: true) { described_class.create!(account: account, settings: invalid) }
      end.to raise_error(ActiveRecord::StatementInvalid, /wxw_account_settings_(object|is_cat)/)
    end
  end

  it 'accepts repeated opt-ins from independently loaded accounts and cascades account deletion' do
    account = Fabricate(:account)
    other = Account.find(account.id)
    account.is_cat = other.is_cat = true
    account.save!
    expect { other.save! }.to_not change(described_class, :count)

    account.delete
    expect(described_class.where(account_id: account.id)).to_not exist
  end

  it 'loads the flags for an account list together' do
    cat = Fabricate(:account, is_cat: true)
    other = Fabricate(:account)
    accounts = Account.where(id: [cat.id, other.id]).to_a

    expect(accounts).to all(satisfy { |account| account.association(:wxw_account_setting).loaded? })
    expect(accounts.index_by(&:id).transform_values(&:is_cat)).to eq(cat.id => true, other.id => false)
  end
end
