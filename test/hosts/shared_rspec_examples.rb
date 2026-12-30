# frozen_string_literal: true

# Expects REAL_ADAPTER to be defined
RSpec.configure do |config|
  config.before { @adapter_in_config_hook = Pecorino.adapter }
  config.after(:suite) { raise "Adapter was not restored" unless Pecorino.adapter.equal?(REAL_ADAPTER) }
end

RSpec.describe "Pecorino" do
  it "uses the test adapter, also in hooks" do
    expect(Pecorino.adapter).to be_a(Pecorino::TestAdapter)
    expect(Pecorino.adapter).to equal(fake_pecorino)
    expect(@adapter_in_config_hook).to equal(fake_pecorino)
  end

  2.times do |n|
    it "starts without any throttles #{n}" do
      throttle = Pecorino::Throttle.new(key: "t", capacity: 1, over_time: 60)
      throttle.request!
      expect { throttle.request! }.to raise_error(Pecorino::Throttle::Throttled)
      fake_pecorino.travel!(120)
      throttle.request!
    end
  end

  context "with the real one" do
    use_real_pecorino!

    it "uses the adapter of the application" do
      expect(Pecorino.adapter).to equal(REAL_ADAPTER)
      expect { fake_pecorino }.to raise_error(/use_fake_pecorino!/)
    end

    context "nested" do
      it "inherits" do
        expect(Pecorino.adapter).to equal(REAL_ADAPTER)
      end

      context "with the test one again" do
        use_fake_pecorino!

        it "overrides" do
          expect(Pecorino.adapter).to equal(fake_pecorino)
        end
      end
    end
  end

  it "is not affected by the sibling context" do
    expect(Pecorino.adapter).to equal(fake_pecorino)
  end
end

RSpec.describe "Pecorino matchers" do
  let(:throttle) { Pecorino::Throttle.new(key: "login", capacity: 2, over_time: 60, block_for: 3600) }

  it "increment_throttle" do
    expect { throttle.request(2) }.to increment_throttle("login").requesting(2).once
    expect { throttle.request }.not_to increment_throttle("login")
    expect { throttle.request }.not_to increment_any_throttles
    expect { expect {}.not_to increment_throttle("signup") }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /Is there a typo/)
    expect { expect {}.to increment_any_throttles }.to raise_error(ArgumentError)
    expect { expect { throttle.request }.to increment_throttle("login").requesting(1) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /to be incremented by a call requesting 1 token in the block, but it was not.\nIt was found to be blocked once/)
    expect { expect { throttle.request }.not_to increment_throttle("login").requesting(1) }.to raise_error(ArgumentError)
  end

  it "fill_throttle" do
    bucket = Pecorino::LeakyBucket.new(key: "uploads", capacity: 3, leak_rate: 100)
    expect { 2.times { bucket.fillup(1) } }.not_to fill_throttle("uploads")
    expect { bucket.fillup(1) }.to fill_throttle("uploads")
    expect { expect { bucket.fillup(-1) }.to fill_throttle("uploads") }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /to fill up in the block, but it did not/)
  end

  it "be_throttled" do
    expect(throttle).not_to be_throttled
    expect { expect("login").to be_throttled }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /no throttle "login" during/)
    fake_pecorino.fill!(key: throttle)
    throttle.request
    expect("login").to be_throttled.for(3600)
    expect(/log/).to be_throttled
    expect { expect(throttle).not_to be_throttled }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /but it is/)
  end

  it "be_throttled_after" do
    expect { throttle.request }.to be_throttled_after(2)
    expect { expect { throttle.request }.to be_throttled_after(2) }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /but call 1 already was/)
  end

  it "throttles_touched and fill!" do
    touched = fake_pecorino.throttles_touched { throttle.request! }
    expect(touched.keys).to contain_exactly("login")
    touched.fill!
    expect { throttle.request! }.to raise_error(Pecorino::Throttle::Throttled)
    expect(touched).to be_throttled
  end

  it "mentions refused requests if an example fails" do
    fake_pecorino.fill!
    throttle.request
    expect(Pecorino::TestAssertions::FailureNote.for(fake_pecorino, "")).to match(/"login": refused 1 token/)
  end

  context "with the real one" do
    use_real_pecorino!

    it "explains itself" do
      expect { expect {}.not_to increment_any_throttles }.to raise_error(/use_fake_pecorino!/)
      expect { expect("a").not_to be_throttled }.to raise_error(/use_fake_pecorino!/)
    end
  end
end
