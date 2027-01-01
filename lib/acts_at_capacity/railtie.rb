# frozen_string_literal: true

if defined?(Rails::Railtie)
  module ActsAtCapacity
    class Railtie < ::Rails::Railtie
      initializer "acts_at_capacity.active_record" do
        ActiveSupport.on_load(:active_record) do
          include ActsAtCapacity::Model
        end
      end

      rake_tasks do
        load File.expand_path("../tasks/acts_at_capacity.rake", __dir__)
      end
    end
  end
end
