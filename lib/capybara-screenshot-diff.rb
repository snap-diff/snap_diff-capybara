# frozen_string_literal: true

# Bundler.require entry point for `gem "capybara-screenshot-diff"` -- the v1
# gem name, which is still published and ships identical files to
# `snap_diff-capybara`. The surviving name owns the logic (including the
# minitest feature detection this door needs just as much), so this is a
# one-line forwarder.
require "snap_diff-capybara"
