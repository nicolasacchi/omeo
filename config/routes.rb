Rails.application.routes.draw do
  devise_for :users, controllers: { registrations: "users/registrations", passwords: "users/passwords" }

  # Active Storage takes direct uploads from anyone, of any size and without a
  # login. The app never uses them: photos go through its own controllers.
  post "rails/active_storage/direct_uploads", to: ->(_env) { [ 404, {}, [] ] }

  get "up" => "rails/health#show", as: :rails_health_check
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  authenticated :user do
    root "dashboard#index", as: :authenticated_root
  end
  root "pages#home"

  get "setup", to: "setup#new"
  post "setup", to: "setup#create"

  get "dashboard", to: "dashboard#index"
  get "activity", to: "dashboard#activity"

  get "invites/:token", to: "family_invites#show", as: :accept_family_invite
  post "invites/:token/accept", to: "family_invites#accept", as: :do_accept_family_invite

  resources :remedies, only: [ :index, :new, :create, :show, :edit, :update, :destroy ], path: "inventory" do
    patch :finish, on: :member
    # Shopping list: request/dismiss a restock, or add a newly bought tube.
    resource :restock, only: [ :create, :update, :destroy ]
    resources :inventory_adjustments, only: [ :new, :create ], as: :adjustments, path: "adjustments"
  end

  get "shopping-list", to: "restocks#index", as: :shopping_list

  # Web Push (VAPID) dose reminders for the PWA
  resources :push_subscriptions, only: [ :create, :destroy ]
  get "push/vapid_public_key", to: "push_subscriptions#vapid_public_key"

  # Dose adherence — record a taken/skipped dose
  resources :dose_events, only: [ :create ]
  resources :scan_sessions, only: [ :index, :new, :create, :show ], path: "scans" do
    member do
      patch :confirm
      patch :cancel
    end
    resources :scan_items, only: [ :update, :destroy ], shallow: true do
      patch :identify, on: :member
    end
  end
  resources :prescriptions, only: [ :index, :new, :create, :show, :edit, :update ] do
    member do
      patch :cancel
      get :duplicate
    end
  end
  resources :family_members, only: [ :create, :show, :destroy ]
  resources :family_invites, only: [ :create, :destroy ]
  resource :settings, only: [ :show, :update ] do
    post :generate_telegram_token
    delete :telegram, action: :unlink_telegram
  end

  resources :api_tokens, only: [ :create, :destroy ]

  # JSON API for external agents and the `remedium` CLI (doc/api.md)
  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      root "meta#index"
      get "me", to: "meta#me"
      get "activity", to: "meta#activity"
      resource :family, only: [ :show, :update ]
      resources :members, only: [ :index, :show, :create, :update, :destroy ]

      resources :remedies, only: [ :index, :show, :create, :update, :destroy ] do
        post :finish, on: :member
        resources :adjustments, only: [ :index, :create ]
        resources :tubes, only: [ :create ]
        resource :restock, only: [ :update, :destroy ]
      end
      get "shopping-list", to: "restocks#index"
      get "dictionary", to: "dictionary#index"

      resources :prescriptions, only: [ :index, :show, :create, :update ] do
        post :cancel, on: :member
        resources :doses, only: [ :index, :create, :destroy ]
      end
      resources :reminders, only: [ :index ] do
        member do
          post :outcome
          post :snooze
        end
      end

      resources :scans, only: [ :index, :show, :create ] do
        member do
          post :confirm
          post :cancel
        end
        resource :image, only: :show, controller: "scan_images"
        resources :items, only: [ :create, :update, :destroy ], controller: "scan_items" do
          post :identify, on: :member
        end
      end
      get "unclear-tubes", to: "unclear_tubes#index"

      # Unknown paths answer in the API's own error shape.
      match "*path", to: "meta#not_found", via: :all
    end
  end

  post "telegram/webhook", to: "telegram_webhook#receive"

  # What an external agent needs to start, without an account: a short
  # introduction and the installer of the `remedium` CLI.
  get "llms.txt", to: "agents#index", as: :llms, format: false
  get "cli/install.sh", to: "agents#install", as: :cli_install, format: false
end
