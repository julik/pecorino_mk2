# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "active_record"
require "pecorino_mk2"

RSpec.configure { |config| config.include Pecorino::TestHelper }

RSpec.describe "Failing" do
  it "fails because of a throttle" do
    fake_pecorino.fill!
    Pecorino::Throttle.new(key: "login", capacity: 1, over_time: 60).request
    expect(429).to eq(200)
  end

  it "fails because of the wrong key" do
    fake_pecorino.fill!(key: "signup")
    expect(200).to eq(429)
  end
end
