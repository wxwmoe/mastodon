# frozen_string_literal: true

module Wxw::StatusFormatSnapshotConcern
  def build_snapshot(**)
    super.tap do |snapshot|
      snapshot.status = self
      snapshot.wxw_write_setting(:text_type, wxw_setting(:text_type))
    end
  end
end
