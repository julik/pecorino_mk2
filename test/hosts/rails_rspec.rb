# frozen_string_literal: true

require_relative "app"
require "rspec/rails"
require_relative "shared_rspec_examples"

# Example groups with a type also run the Minitest lifecycle hooks
RSpec.describe "Pecorino", type: :model do
  include ActiveSupport::Testing::TimeHelpers

  it "installs just one test adapter" do
    expect(Pecorino::TestAdapter).not_to receive(:new)
    expect(Pecorino.adapter).to equal(test_pecorino)
  end

  it "follows the Rails time helpers" do
    BOOT_THROTTLE.request!
    expect(BOOT_THROTTLE.request).to be_blocked
    travel(120) { expect(BOOT_THROTTLE.request).not_to be_blocked }
  end
end
