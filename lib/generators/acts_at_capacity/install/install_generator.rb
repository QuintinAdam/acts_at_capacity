# frozen_string_literal: true

require "rails/generators"
require "rails/generators/active_record"

module ActsAtCapacity
  module Generators
    class InstallGenerator < ::Rails::Generators::Base
      include ::ActiveRecord::Generators::Migration

      source_root File.expand_path("templates", __dir__)
      desc "Generates the acts_at_capacity initializer and 5-table database migration."

      def copy_initializer
        template "initializer.rb.tt", "config/initializers/acts_at_capacity.rb"
      end

      def copy_migration
        migration_template "create_acts_at_capacity_tables.rb.tt",
                           "db/migrate/create_acts_at_capacity_tables.rb",
                           migration_version: migration_version
      end

      def self.next_migration_number(dirname)
        ::ActiveRecord::Generators::Base.next_migration_number(dirname)
      end

      private

      def migration_version
        "[#{::ActiveRecord::VERSION::MAJOR}.#{::ActiveRecord::VERSION::MINOR}]"
      end
    end
  end
end
