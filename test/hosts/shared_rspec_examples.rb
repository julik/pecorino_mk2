# frozen_string_literal: true

# Expects REAL_ADAPTER to be defined
RSpec.configure do |config|
  config.before { @adapter_in_config_hook = Pecorino.adapter }
  config.after(:suite) { raise "Adapter was not restored" unless Pecorino.adapter.equal?(REAL_ADAPTER) }
end

RSpec.describe "Pecorino" do
  it "uses the test adapter, also in hooks" do
    expect(Pecorino.adapter).to be_a(Pecorino::TestAdapter)
    expect(Pecorino.adapter).to equal(test_pecorino)
    expect(@adapter_in_config_hook).to equal(test_pecorino)
  end

  2.times do |n|
    it "starts without any throttles #{n}" do
      throttle = Pecorino::Throttle.new(key: "t", capacity: 1, over_time: 60)
      throttle.request!
      expect { throttle.request! }.to raise_error(Pecorino::Throttle::Throttled)
      test_pecorino.travel!(120)
      throttle.request!
    end
  end

  context "with the real one" do
    use_real_pecorino!

    it "uses the adapter of the application" do
      expect(Pecorino.adapter).to equal(REAL_ADAPTER)
      expect { test_pecorino }.to raise_error(/use_test_pecorino!/)
    end

    context "nested" do
      it "inherits" do
        expect(Pecorino.adapter).to equal(REAL_ADAPTER)
      end

      context "with the test one again" do
        use_test_pecorino!

        it "overrides" do
          expect(Pecorino.adapter).to equal(test_pecorino)
        end
      end
    end
  end

  it "is not affected by the sibling context" do
    expect(Pecorino.adapter).to equal(test_pecorino)
  end
end

RSpec.describe "Pecorino matchers" do
  let(:throttle) { Pecorino::Throttle.new(key: "login", capacity: 2, over_time: 60, block_for: 3600) }

  it "increment_throttle" do
    expect { throttle.request(2) }.to increment_throttle("login").requesting(2).once
    expect { throttle.request }.not_to increment_throttle
    expect { expect { throttle.request }.to increment_throttle("login").requesting(1) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /to be incremented by a call requesting 1 token in the block, but it was not.\nIt was found to be blocked once/)
    expect { expect { throttle.request }.not_to increment_throttle.requesting(1) }.to raise_error(ArgumentError)
  end

  it "be_throttled" do
    expect(throttle).not_to be_throttled
    expect { expect("login").to be_throttled }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /it is not blocked/)
    test_pecorino.fill!(key: throttle)
    throttle.request
    expect("login").to be_throttled.for(3600)
    expect(/log/).to be_throttled
    expect { expect(throttle).not_to be_throttled }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /but it is/)
  end

  it "assertions" do
    expect(assert_throttle_incremented(key: "login") { throttle.request && 1 }).to eq(1)
    expect { refute_throttle_incremented }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /not to be incremented/)
    expect { assert_throttled(key: "login") }.to raise_error(RSpec::Expectations::ExpectationNotMetError)
  end

  context "with the real one" do
    use_real_pecorino!

    it "explains itself" do
      expect { expect {}.not_to increment_throttle }.to raise_error(/use_test_pecorino!/)
      expect { expect("a").not_to be_throttled }.to raise_error(/use_test_pecorino!/)
    end
  end
end
