# frozen_string_literal: true

module Wxw::WebRegistration
  private

  def require_web_registration(html: false)
    locale = requested_locale
    locale ||= available_locale_or_nil(params[:locale]) unless ENV['FORCE_DEFAULT_LOCALE'] == 'true'
    message = I18n.t('wxw.registration_questions.web_only', locale: locale || I18n.locale)

    if html
      render plain: message, status: 403
    else
      render json: { error: message }, status: 403
    end
  end
end
