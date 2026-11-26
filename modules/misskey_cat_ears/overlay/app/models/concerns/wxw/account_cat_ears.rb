# frozen_string_literal: true

module Wxw::AccountCatEars
  extend ActiveSupport::Concern

  included do
    has_one :wxw_account_setting, class_name: 'Wxw::AccountSetting', inverse_of: :account, dependent: nil
    default_scope { preload(:wxw_account_setting) }

    attribute :is_cat, :boolean
    validates :is_cat, inclusion: { in: [true, false] }, if: -> { attribute_came_from_user?('is_cat') }
    after_save :persist_wxw_cat_ears, if: :saved_change_to_is_cat?
  end

  def cat?
    return self[:is_cat] if attribute_came_from_user?('is_cat')

    wxw_account_setting&.settings&.fetch('is_cat', false) || false
  end
  alias is_cat cat?
  alias is_cat? cat?

  def is_cat=(value)
    return if self.class.type_for_attribute('is_cat').cast(value) == is_cat

    is_cat_will_change!
    super
  end

  private

  def persist_wxw_cat_ears
    Wxw::AccountSetting.write_key(id, 'is_cat', self[:is_cat].presence)
    association(:wxw_account_setting).reset
  end
end
