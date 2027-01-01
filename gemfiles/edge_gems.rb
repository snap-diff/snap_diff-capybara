# frozen_string_literal: true

eval_gemfile "../gems.rb"

git "https://github.com/rails/rails.git" do
  gem "activesupport"
  gem "actionpack"
end
