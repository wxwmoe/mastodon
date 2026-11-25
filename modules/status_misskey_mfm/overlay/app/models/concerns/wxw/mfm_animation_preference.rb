# frozen_string_literal: true

module Wxw::MfmAnimationPreference
  extend ActiveSupport::Concern

  included do
    namespace :web do
      setting :wxw_mfm_animation, default: 'system', in: %w(system on off)
    end
  end
end
