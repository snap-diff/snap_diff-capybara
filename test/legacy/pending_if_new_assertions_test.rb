# frozen_string_literal: true

require "test_helper"

# LEGACY SURFACE (test/legacy/, see the Rakefile): pending_if_new is removed
# in 2.1; the record modes replace it.
class PendingIfNewAssertionsTest < ActiveSupport::TestCase
  def run_inner_test(teardown: nil, &block)
    test_class = Class.new(::Minitest::Test) do
      include SnapDiff::Minitest::Assertions
      include DSLStub

      define_method(:test_it, &block)
      define_method(:teardown, &teardown) if teardown
    end
    test_class.new(:test_it).run
  end

  test "#before_teardown skips the test when pending_if_new is enabled and a screenshot has no baseline" do
    SnapDiff::Vcs.stub(:checkout_vcs, false) do
      SnapDiff.config.stub(:pending_if_new, true) do
        result = run_inner_test { screenshot("a") }

        assert_predicate result, :skipped?
        assert_equal(
          "No baseline for: a. Commit the captured screenshots to record them.",
          result.failures.first.message
        )
      end
    end
  end

  test "#before_teardown does not mask a real teardown error behind a pending skip" do
    SnapDiff::Vcs.stub(:checkout_vcs, false) do
      SnapDiff.config.stub(:pending_if_new, true) do
        result = run_inner_test(teardown: proc {
          super()
          raise "boom from teardown"
        }) { screenshot("a") }

        refute_predicate result, :skipped?
        assert_predicate result, :error?
      end
    end
  end

  test "#before_teardown does not skip the test when pending_if_new is disabled" do
    SnapDiff::Vcs.stub(:checkout_vcs, false) do
      SnapDiff.config.stub(:pending_if_new, false) do
        result = run_inner_test { screenshot("a") }

        assert_predicate result, :passed?
      end
    end
  end
end
