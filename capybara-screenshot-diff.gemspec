# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "snap_diff/version"

Gem::Specification.new do |spec|
  spec.name = "capybara-screenshot-diff"
  spec.version = SnapDiff::VERSION
  spec.authors = ["Uwe Kubosch"]
  spec.email = ["uwe@kubosch.no"]
  spec.summary = "Visual regression testing for Capybara — screenshot diffs in your test suite"
  spec.description = "Take screenshots in your Capybara tests, commit the baselines to git, " \
    "and let your suite fail on unintended visual changes. Runs offline, no SaaS."
  spec.homepage = "https://github.com/snap-diff/snap_diff-capybara"
  spec.required_ruby_version = ">= 3.2"
  spec.license = "MIT"
  spec.metadata["allowed_push_host"] = "https://rubygems.org/"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/master/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/master/docs/snapdiff.md"
  spec.metadata["rubygems_mfa_required"] = "true"
  # Allow-list: everything a consumer needs at runtime plus the shipped docs.
  # Build/dev files (gems.rb, Rakefile, the gemspec itself, tests, CI) stay out.
  spec.files = `git ls-files -z`.split("\x0")
    .grep(%r{\A(lib/|exe/|docs/|README\.md\z|LICENSE\.txt\z|CHANGELOG\.md\z)})
    # Contributor docs: they describe releasing this gem and running its own suite
    # via bin/dtest, which is not packaged. Nothing a consumer can act on.
    .grep_v(%r{\Adocs/(RELEASE_PREP|docker-testing)\.md\z})
    # Diagram SOURCES. The rendered .png ships (README embeds it); the .html it
    # was generated from is a maintainer artifact -- regenerate it with the
    # diagram-design skill, see .okf/gem/diagram-export.md.
    .grep_v(%r{\Adocs/images/.*\.html\z})

  # `snap_diff doctor` is the one packaged executable; it only reads config
  # and environment, never changes comparison or rendering behavior.
  spec.bindir = "exe"
  spec.executables = ["snap_diff"]
  spec.require_paths = ["lib"]

  spec.add_development_dependency "actionpack", ">= 7.1", "< 9"
  spec.add_development_dependency "activesupport", ">= 7.1", "< 9"
  # gems.rb pins the tested floor (>= 3.26) and the code relies on Capybara 3
  # APIs, so the older advertised floor was never exercised.
  spec.add_runtime_dependency "capybara", ">= 3.26", "< 4"
  # 2.1 removed the driver abstraction: libvips is the only backend, so the
  # gem that binds it is a hard dependency rather than something the user is
  # told to add. Without this an install resolves fine and then dies at the
  # first comparison -- a resolver error is the better failure.
  #
  # ruby-vips 2.x is the current major line; the gem itself needs system
  # libvips >= 8.2, which no gemspec constraint can express -- see
  # docs/drivers.md for the system package.
  spec.add_runtime_dependency "ruby-vips", ">= 2.0", "< 3"
end
