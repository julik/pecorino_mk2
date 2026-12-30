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
