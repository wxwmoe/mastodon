# frozen_string_literal: true

module Wxw::ReactionPreferences
  extend ActiveSupport::Concern

  included do
    namespace :web do
      setting :wxw_favourite_button, default: 'direct', in: %w(direct tray)
      setting :wxw_reaction_bar, default: 'auto', in: %w(auto always never)
      setting :wxw_reaction_order, default: 'auto', in: %w(auto arrival count available)
      setting :wxw_reaction_merge, default: 'auto', in: %w(auto always never)
    end
  end

  def wxw_reaction_order
    as_json.fetch(:'web.wxw_reaction_order') { as_json[:'web.wxw_available_reactions_first'] ? 'available' : 'auto' }
  end
end
