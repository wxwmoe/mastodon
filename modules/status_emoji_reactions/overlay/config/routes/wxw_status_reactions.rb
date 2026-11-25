namespace :api, format: false do
  namespace :v1 do
    resource :wxw_reaction_tray, path: 'wxw/emoji/reactions', only: [:show, :create]
    scope 'wxw/statuses', controller: :wxw_status_reactions do
      post 'reactions', action: :index
      scope ':status_id/reactions', constraints: { status_id: /\d+/ } do
        get '/', action: :show
        scope ':name', constraints: { name: /[^\/]+/ } do
          put '/', action: :update
          delete '/', action: :destroy
          get 'accounts', action: :accounts
        end
      end
    end
  end
end
