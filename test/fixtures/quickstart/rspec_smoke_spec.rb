# frozen_string_literal: true

# Runs through the documented RSpec quick start (README.md / docs/snapdiff.md):
# `snap_diff/integrations/rspec` was required before this file loaded, the
# `type: :system` example group gets SnapDiff::DSL, and the registered
# `match_screenshot` matcher drives the DSL assertion. The browser is stubbed
# by the probe (ScreenshoterStub); no driver is launched.
RSpec.describe "documented RSpec quick start", type: :system do
  it "exposes SnapDiff::DSL and the match_screenshot matcher" do
    expect(self.class.ancestors).to include SnapDiff::DSL
    expect(self).to respond_to(:screenshot)
    expect(Object.new).to match_screenshot("a")
    expect(SnapDiff.session.assertions.map(&:status)).to eq([:new])
    expect(SnapDiff::SnapManager.snapshot("a").path).to exist
  end
end
