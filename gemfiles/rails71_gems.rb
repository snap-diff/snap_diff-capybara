# frozen_string_literal: true

eval_gemfile "../gems.rb"

gem "activesupport", "~> 7.1.0", require: %w[logger active_support/deprecator active_support]
gem "actionpack", "~> 7.1.0", require: %w[action_controller action_dispatch]
