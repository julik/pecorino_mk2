## 1.0.0

- **BREAKING CHANGE** The gem is now called `pecorino_mk2`. The module is still called `Pecorino`.
- **BREAKING CHANGE** Require Ruby 3.2 and Rails 7.2 or newer
- Add an adapter for MySQL, usable with both `trilogy` and `mysql2`
- Create the tables using bare SQL from `lib/pecorino/schema`. New tables use the `key` as primary key and `timestamptz` on PostgreSQL. Tables created by earlier versions continue to work.
- Fix concurrent conditional fillups on PostgreSQL accepting more tokens than the bucket can hold, or raising a `NotNullViolation`
- Fix `fillup` on PostgreSQL and SQLite losing tokens if the bucket had leaked out before the call
- Fix a conditional fillup with 0 tokens getting rejected on PostgreSQL and SQLite
- Fix `prune!` not deleting anything on SQLite. Leaky buckets last touched by an earlier version will not get pruned until they are touched again.
- Fix `prune!` of the memory adapter deleting buckets which are still in use
- Skip locked rows in `prune!` on PostgreSQL and MySQL and delete in batches, so that pruning neither waits for nor deadlocks with fillups
- Add `Throttle#state`, and fix `CachedThrottle#state` raising a `NoMethodError` because of it missing
- Add `Pecorino::TestHelper` for Minitest and RSpec. With Rails it is active by default, so the tests of your application now use throttles in memory which follow Rails time helpers and Timecop, but not leap seconds and corrections of the system clock. Call `use_real_pecorino!` in the test class to opt out.
- Add `assert_throttle_incremented`, `assert_throttled`, their `refute_` counterparts and `assert_throttled_after` for Minitest, and matching matchers for RSpec
- Add `test_pecorino.fill!` to have throttles refuse requests until the test moves the time, and `test_pecorino.throttles_touched` to find out which throttles something uses
- Add `assert_throttle_filled` and `fill_throttle` to check whether a throttle got full at some point, without having to freeze the time
- Fail the assertions if their `key:` does not match any throttle used in the test, as there is likely a typo in it
- Mention every `fill!` which had no effect when a test fails
- Mention the requests refused by Pecorino if a test fails
- `Throttle` and `LeakyBucket` without an explicit `adapter:` look up `Pecorino.adapter` when they get called and not when they get created, so they can be stored in constants
- Fix the blocks which `CachedThrottle` writes to the cache never expiring from it
- Do not write to the database when a conditional fillup is rejected

## 0.7.4

- Ensure deprecated ActiveRecord::Base.connection is replaced with ActiveRecord::Base.connection_pool.with_connection. This prevents permanent connection checkout

## 0.7.3

- Fix a number of YARD issues and generate both .rbi and .rbs typedefs

## 0.7.2

- Set up a workable test harness for testing on both Rails 8 (Ruby 3.x) and Rails 7 (Ruby 2.x)

## 0.7.1

- Release dependency constraint to permit Rails 8 (not thoroughly validated yet)

## 0.7.0

- Allow `Pecorino.adapter` to be assigned, and add `adapter:` to all classes. This allows the adapter for Pecorino to be configured manually and overridden in an initializer.
- Add Redis-based adapter derived from Prorate
- Formalize and test the adapter API
- Add a memory-based adapter for single-process applications (and as a reference)
- For SQLite tables, do not use UUID primary keys - there is no need for that, and SQLite does not have a antive UUID gen functin that is enabled on all builds

## 0.6.0

- Add `Pecorino::Block` for setting blocks directly. These are available both to `Throttle` with the same key and on their own. This can be used to set arbitrary blocks without having to configure a `Throttle` first.

## 0.5.0

- Add `CachedThrottle` for caching the throttle blocks. This allows protection to the database when the throttle is in a blocked state.
- Add `Throttle#throttled` for silencing alerts
- **BREAKING CHANGE** Remove `Throttle::State#retry_after`, because there is no reasonable value for that member if the throttle is not in the "blocked" state
- Allow accessing `Throttle::State` from the `Throttled` exception so that the blocked throttle state can be cached downstream (in Rails cache, for example)
- Make `Throttle#request!` return the new state if there was no exception raised

## 0.4.1

- Make sure Pecorino works on Ruby 2.7 as well by removing 3.x-exclusive syntax

## 0.4.0

- Use Bucket#connditional_fillup inside Throttle and throttle only when the capacity _would_ be exceeded, as opposed
  to throttling when capacity has already been exceeded. This allows for finer-grained throttles such as
  "at most once in", where filling "exactly to capacity" is a requirement. It also provides for more accurate
  and easier to understand throttling in general.
- Make sure Bucket#able_to_accept? allows the bucket to be filled to capacity, not only to below capacity
- Improve YARD documentation
- Allow "conditional fillup" - only add tokens to the leaky bucket if the bucket has enough space.
- Fix `over_time` leading to incorrect `leak_rate`. The divider/divisor were swapped, leading to the inverse leak rate getting computed.

## 0.3.0

- Allow `over_time` in addition to `leak_rate`, which is a more intuitive parameter to tweak
- Set default `block_for` to the time it takes the bucket to leak out completely instead of 30 seconds

## 0.2.0

- [Add support for SQLite](https://github.com/cheddar-me/pecorino/pull/9)
- [Use comparisons in SQL to determine whether the leaky bucket did overflow](https://github.com/cheddar-me/pecorino/pull/8)
- [Change the way Structs are defined to appease Tapioca/Sorbet](https://github.com/cheddar-me/pecorino/pull/6)

## 0.1.0

- Initial release
