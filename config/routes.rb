# frozen_string_literal: true

ActsAtCapacity::Engine.routes.draw do
  root to: "diagnostics#show"
  resource :diagnostics, only: :show
  resources :calendars, only: :show, param: :holder_key, constraints: { holder_key: %r{[^/]+} }
  post "exceptions/toggle", to: "exceptions#toggle", as: :toggle_exception
  post "rules/date", to: "rules#upsert_date", as: :upsert_date_rule
  post "rules/weekday", to: "rules#upsert_weekday", as: :upsert_weekday_rule
end
