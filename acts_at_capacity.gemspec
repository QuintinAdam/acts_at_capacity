# frozen_string_literal: true

require_relative "lib/acts_at_capacity/version"

Gem::Specification.new do |spec|
  spec.name = "acts_at_capacity"
  spec.version = ActsAtCapacity::VERSION
  spec.authors = ["Quintin Adam"]
  spec.email = ["quintin@quintinadam.com"]

  spec.summary = "Modular capacity caps, calendar exceptions, cutoffs, and atomic reservations for Rails."
  spec.description = <<~DESC
    acts_at_capacity is a zero-dependency-core Ruby gem and optional mountable Rails Engine
    for managing daily and time-slot capacity limits, multi-month availability calendars,
    hierarchical parent/child exceptions, timezone-aware cutoff and lead-time rules, and
    race-condition-proof atomic reservations with TTL checkout holds and an append-only ledger.
  DESC
  spec.homepage = "https://quintinadam.github.io/acts_at_capacity/guide/"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"

  repo_url = "https://github.com/QuintinAdam/acts_at_capacity"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = repo_url
  spec.metadata["changelog_uri"] = "#{repo_url}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{repo_url}/issues"
  spec.metadata["documentation_uri"] = "#{repo_url}/wiki"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir.glob(
    "{lib,app,config,skills}/**/*"
  ).select { |path| File.file?(path) && !File.basename(path).start_with?(".") } +
               %w[LICENSE README.md CHANGELOG.md].select { |path| File.file?(path) }

  spec.require_paths = ["lib"]

  spec.add_dependency "activemodel", ">= 7.1"
  spec.add_dependency "activerecord", ">= 7.1"
  spec.add_dependency "activesupport", ">= 7.1"
  spec.add_dependency "railties", ">= 7.1"
end
