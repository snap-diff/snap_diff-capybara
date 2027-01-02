# frozen_string_literal: true

require "test_helper"

# LEGACY SURFACE (test/legacy/, see the Rakefile): the fail_if_new boolean is
# removed in 2.1; the record modes replace it.
class FailIfNewPrecedenceTest < ActiveSupport::TestCase
  def config
    SnapDiff.config
  end

  def with_env_ci(value)
    original = ENV["CI"]
    ENV["CI"] = value
    yield
  ensure
    ENV["CI"] = original
  end

  test "an unset fail_if_new reads ENV['CI'] live, not once at require time" do
    config.fail_if_new = nil

    with_env_ci(nil) { assert_equal false, config.fail_if_new }
    with_env_ci("") { assert_equal false, config.fail_if_new, "an empty CI is not CI" }
    with_env_ci("true") { assert_equal true, config.fail_if_new }
  end

  test "an explicit fail_if_new outranks ENV['CI'] in both directions" do
    config.fail_if_new = false
    with_env_ci("true") { assert_equal false, config.fail_if_new, "the user said false under CI=true" }

    config.fail_if_new = true
    with_env_ci(nil) { assert_equal true, config.fail_if_new, "the user said true off CI" }

    config.fail_if_new = nil
    with_env_ci("true") { assert_equal true, config.fail_if_new, "nil hands it back to the environment" }
  end
end
