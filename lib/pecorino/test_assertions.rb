# frozen_string_literal: true

# Checks for what your application did with its throttles, with a module to include for every supported test framework.
# {Pecorino::TestHelper} picks the right one. All of them need the test adapter, and raise with `use_real_pecorino!`.
module Pecorino::TestAssertions
  # Do not include this module or define constants in the two below. Inside of a test class they would take precedence over the
  # constants of the application, and `Subject` is a perfectly fine name for a model.
  autoload :Minitest, "pecorino/test_assertions/minitest"
  autoload :RSpec, "pecorino/test_assertions/rspec"

  autoload :Subject, "pecorino/test_assertions/subject"
  autoload :Usage, "pecorino/test_assertions/usage"
  autoload :Limit, "pecorino/test_assertions/limit"
  autoload :FailureNote, "pecorino/test_assertions/failure_note"
  autoload :BeThrottledAfter, "pecorino/test_assertions/be_throttled_after"
  autoload :Increments, "pecorino/test_assertions/increments"
  autoload :Blocks, "pecorino/test_assertions/blocks"
  autoload :IncrementThrottle, "pecorino/test_assertions/increment_throttle"
  autoload :Filling, "pecorino/test_assertions/filling"
  autoload :FillThrottle, "pecorino/test_assertions/fill_throttle"
  autoload :BeThrottled, "pecorino/test_assertions/be_throttled"
end
