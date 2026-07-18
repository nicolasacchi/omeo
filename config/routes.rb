Rails.application.routes.draw do
  devise_for :users, controllers: { registrations: "users/registrations" }

  get "up" => "rails/health#show", as: :rails_health_check
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  authenticated :user do
    root "remedies#index", as: :authenticated_root
  end
  root "pages#home"

  get "setup", to: "setup#new"
  post "setup", to: "setup#create"

  get "invites/:token", to: "family_invites#show", as: :accept_family_invite
  post "invites/:token/accept", to: "family_invites#accept", as: :do_accept_family_invite

  resources :remedies, only: [ :index, :show, :edit, :update ], path: "inventory" do
    resources :inventory_adjustments, only: [ :new, :create ], as: :adjustments, path: "adjustments"
  end
  resources :scan_sessions, only: [ :new, :create, :show ], path: "scans" do
    member do
      patch :confirm
      patch :cancel
    end
    resources :scan_items, only: [ :update, :destroy ], shallow: true
  end
  resources :prescriptions, only: [ :index, :new, :create, :show, :edit, :update ] do
    member do
      patch :cancel
      get :duplicate
    end
  end
  resources :family_members, only: [ :create, :destroy ]
  resources :family_invites, only: [ :create, :destroy ]
  resource :settings, only: [ :show, :update ] do
    post :generate_telegram_token
  end

  post "telegram/webhook", to: "telegram_webhook#receive"
end
