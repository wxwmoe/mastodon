# frozen_string_literal: true

class Wxw::RegistrationQuestions
  include ActiveModel::Model

  ANSWER_SIZE_LIMIT = 420
  FIELDS = %w(question_1 question_2 question_3).freeze

  attr_accessor(*FIELDS)

  def to_reason
    FIELDS.each_with_index.filter_map do |field, index|
      answer = public_send(field).to_s.strip
      "#{index + 1}. #{answer}" if answer.present?
    end.join("\n")
  end
end
