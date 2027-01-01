# frozen_string_literal: true

if defined?(Rails::Engine)
  module ActsAtCapacity
    class Engine < ::Rails::Engine
      isolate_namespace ActsAtCapacity

      initializer "acts_at_capacity.assets" do |app|
        if app.config.respond_to?(:assets) && app.config.assets.respond_to?(:precompile)
          app.config.assets.precompile += %w[
            acts_at_capacity/engine.css
            acts_at_capacity/capacity_controller.js
          ]
        end
      end

      initializer "acts_at_capacity.helpers" do
        ActiveSupport.on_load(:action_controller_base) do
          helper ActsAtCapacity::CalendarHelper
        end
      end
    end
  end
end
