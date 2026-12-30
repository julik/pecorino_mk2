# Pecorino mk2

This is the actively maintained version of [pecorino](https://rubygems.org/gems/pecorino), by its original author. The gem is called `pecorino_mk2`, the module is still called `Pecorino`.

Pecorino is a rate limiter based on the concept of leaky buckets, or more specifically - based on the [generic cell rate](https://brandur.org/rate-limiting) algorithm. It uses your DB as the storage backend for the throttles. It is compact, easy to install, and does not require additional infrastructure. The approach used by Pecorino has been previously used by [prorate](https://github.com/WeTransfer/prorate) with Redis, and that approach has proven itself.

Pecorino is designed to integrate seamlessly into any Rails application, and will use either:

* A memory store (good enough if you have just 1 process)
* A PostgreSQL, MySQL or SQLite database
* A Redis instance

If you would like to know more about the leaky bucket algorithm: [this article](http://live.julik.nl/2022/08/the-unreasonable-effectiveness-of-leaky-buckets) or the [Wikipedia article](https://en.wikipedia.org/wiki/Leaky_bucket) are both good starting points. [This Wikipedia article](https://en.wikipedia.org/wiki/Generic_cell_rate_algorithm) describes the generic cell rate algorithm in more detail as well.

## Installation

Add this line to your application's Gemfile:

```ruby
gem "pecorino_mk2"
```

And then execute:

    $ bundle install
    $ bin/rails g pecorino:install
    $ bin/rails db:migrate

The tables get created using bare SQL. If you do not use Rails migrations, feed the file for your database from [lib/pecorino/schema](lib/pecorino/schema) to it directly:

    $ psql my_database < lib/pecorino/schema/postgres.sql

### Upgrading from pecorino 0.7.x

Replace `pecorino` with `pecorino_mk2` in your Gemfile - do not use both, since they define the same module. You need at least Ruby 3.2 and Rails 7.2. The tables you already have will continue to work, there is no need to migrate them.

## Usage

Once the installation is done you can use Pecorino to start defining your throttles. Imagine you have a resource called `vault` and you want to limit the number of updates to it to 5 per second. To achieve that, instantiate a new `Throttle` in your controller or job code, and then trigger it using `Throttle#request!`. A call to `request!` registers 1 token getting added to the bucket. If the bucket would overspill (your request would make it overflow), or the throttle is currently in "block" mode (has recently been triggered), a `Pecorino::Throttle::Throttled` exception will be raised.

We call this pattern **prefix usage** - apply throttle before allowing the action to proceed. This is more secure than registering an action after it has taken place.

```ruby
throttle = Pecorino::Throttle.new(key: "password-attempts-#{the_request.ip}", over_time: 1.minute, capacity: 5, block_for: 30.minutes)
throttle.request!
```
In a Rails controller you can then rescue from this exception to render the appropriate response:

```ruby
rescue_from Pecorino::Throttle::Throttled do |e|
  response.set_header('Retry-After', e.retry_after.to_s)
  render nothing: true, status: 429
end
```

and in a Rack application you can rescue inline:

```ruby
def call(env)
  # ...your code
rescue Pecorino::Throttle::Throttled => e
  [429, {"Retry-After" => e.retry_after.to_s}, []]
end
```

The exception has an attribute called `retry_after` which you can use to render the appropriate 429 response.

Although this approach might be susceptible to race conditions, you can interrogate your throttle before potentially causing an exception - and display an appropriate error message if the throttle would trigger anyway:

```ruby
return render :capacity_exceeded unless throttle.able_to_accept?
```

If you are dealing with a metered resource (like throughput, money, amount of storage...) you can supply the number of tokens to either `request!` or `able_to_accept?` to indicate the desired top-up of the leaky bucket. For example, if you are maintaining user wallets and want to ensure no more than 100 dollars may be taken from the wallet within a certain amount of time, you can do it like so:

```ruby
throttle = Pecorino::Throttle.new(key: "wallet_t_#{current_user.id}", over_time: 1.hour, capacity: 100, block_for: 3.hours)
throttle.request!(20) # Attempt to withdraw 20 dollars
throttle.request!(20) # Attempt to withdraw 20 dollars more
throttle.request!(20) # Attempt to withdraw 20 dollars more
throttle.request!(20) # Attempt to withdraw 20 dollars more
throttle.request!(20) # Attempt to withdraw 20 dollars more
throttle.request!(2) # Attempt to withdraw 2 dollars more, will raise `Throttled` and block withdrawals for 3 hours
```

## Performing a block only if it would be allowed by the throttle

You can use Pecorino to avoid nuisance alerting - use it to limit the alert rate:

```ruby
alert_nuisance_t = Pecorino::Throttle.new(key: "disk-full-alert", over_time: 2.hours, capacity: 1, block_for: 2.hours)
alert_nuisance_t.throttled do
  Slack.alerts.deliver("Disk is full again! please investigate!")
end
```

This will not raise any exceptions. The `throttled` method performs **prefix throttling** to prevent multiple callers hitting the throttle at the same time, so it is guaranteed to be atomic.

## Postfix topup of the throttle

In addition to use case where you would want to trigger the throttle before performing an action, there are legitimate use cases where you actually want to use the throttle as a _meter_ instead, measuring the effect of an action which has already been permitted – and then only make it trigger on a subsequent action. This **postfix usage** is less secure, but it allows for a different sequencing of calls. Imagine you want to implement the popular [circuit breaker pattern](https://dzone.com/articles/introduction-to-the-circuit-breaker-pattern) where all your nodes are able to share the error rate information between them. Pecorino gives you all the tools to implement a binary state circuit breaker (open or closed) based on an error rate. Imagine you want to stop sending requests if the service you are calling raises `Timeout::Error` frequently. Then your call to the service could look like this:

```ruby
begin
  error_rate_throttle = Pecorino::Throttle.new("some-fancy-ai-api-errors", capacity: 10, over_time: 30.seconds, block_for: 120.seconds)

  if error_rate_throttle.able_to_accept? # See whether adding 1 request will overflow the error rate
    fancy_ai_api.post_chat_message("Imagine I am a rocket scientist on a moonbase. Invent me...")
  else
    raise "The error rate for fancy_ai_api has been exceeded"
  end
rescue Timeout::Error
  error_rate_throttle.request(1) # use bang-less method since we do not need the Throttled exception
  raise
end
```

This way, every time there is an error on the "fancy AI service" the throttle will be triggered, and if it overflows - a subsequent request will be blocked.

## A note on database transactions

Pecorino uses your main database. When calling the `Throttle` or `LeakyBucket` objects, SQL queries will be performed by Pecorino and those queries may result in changes to data. If you are currently inside a database transaction, your bucket topups or set blocks may get reverted. For example, imagine you have a controller like this:

```ruby
class WalletController < ApplicationController
  rescue_from Pecorino::Throttle::Throttled do |e|
    response.set_header('Retry-After', e.retry_after.to_s)
    render nothing: true, status: 429
  end

  def withdraw
    Wallet.transaction do
      t = Pecorino::Throttle.new("wallet_#{current_user.id}_max_withdrawal", capacity: 200_00, over_time: 5.minutes)
      t.request!(10_00)
      current_user.wallet.withdraw(Money.new(10, "EUR"))
    end
  end
end
```

what will happen is that even though the `withdraw()` call is not going to be performed, the increment of the throttle will not either, because the exception will result in a `ROLLBACK`.

If you need to use Pecorino in combination with transactions, you will need to design with that in mind. Either call `Throttle` before entering the `transaction do`:

```ruby
def withdraw
  t = Pecorino::Throttle.new("wallet_#{current_user.id}_max_withdrawal", capacity: 200_00, over_time: 5.minutes)
  t.request!(10_00)
  Wallet.transaction do
    current_user.wallet.withdraw(Money.new(10, "EUR"))
  end
end
```

or use the `request()` method instead to still commit:

```ruby
def withdraw
  Wallet.transaction do
    t = Pecorino::Throttle.new("wallet_#{current_user.id}_max_withdrawal", capacity: 200_00, over_time: 5.minutes)
    throttle_state = t.request(10_00)
    return render(nothing: true, status: 429) if throttle_state.blocked?

    current_user.wallet.withdraw(Money.new(10, "EUR"))
  end
end
```

Note also that this behaviour might be desirable for your use case (that the throttle and the data update together in
a transactional manner) – it just helps to be aware of it.

On MySQL there is one more thing to be aware of: with the default `REPEATABLE READ` isolation, a transaction which has already read something will not see blocks set by others after that. The fillups are not affected, because they lock the bucket and always use its current level. Bucket keys on MySQL can be at most 255 characters long.

## Using just the leaky bucket

Sometimes you don't want to use a throttle, but you want to track the amount added to the leaky bucket over time. A lower-level abstraction is available for that purpose in the form of the `LeakyBucket` class. It will not raise any exceptions and will not install blocks, but will permit you to track a bucket's state over time:


```ruby
b = Pecorino::LeakyBucket.new(key: "some_b", capacity: 100, leak_rate: 1)
b.fillup(2) #=> Pecorino::LeakyBucket::State(full?: false, level: 2.0)
sleep 0.2
b.state #=> Pecorino::LeakyBucket::State(full?: false, level: 1.8)
```

Check out the inline YARD documentation for more options. Do take note of the differences between `fillup()` and `fillup_conditionally` as you
might want to pick one or the other depending on your use case.

## Cleaning out stale buckets and blocks from the database

We recommend running the following bit of code every couple of hours (via cron or similar) to delete the stale blocks and leaky buckets from the system:

```ruby
Pecorino.prune!
```

## Testing your application

In your tests Pecorino keeps the throttles in memory, and every test starts without any. With Rails this happens automatically, both with Minitest and with RSpec. If you do not use Rails, include the helper yourself:

```ruby
# Minitest
class Minitest::Test
  include Pecorino::TestHelper
end

# RSpec
RSpec.configure do |config|
  config.include Pecorino::TestHelper
end
```

Imagine a login which only counts the invalid attempts:

```ruby
class LoginsController < ApplicationController
  rescue_from(Pecorino::Throttle::Throttled) { head :too_many_requests }

  def create
    throttle = Pecorino::Throttle.new(key: "login:#{request.remote_ip}", capacity: 5, over_time: 1.hour)
    return head(:too_many_requests) unless throttle.able_to_accept?
    return head(:ok) if params[:password] == "correct"
    throttle.request!
    head :unauthorized
  end
end
```

You can test it like this:

```ruby
class LoginTest < ActionDispatch::IntegrationTest
  test "only counts invalid logins" do
    assert_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "wrong"} }
    refute_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "correct"} }
  end

  test "refuses to log in once there were too many attempts" do
    fake_pecorino.fill!(key: "login:127.0.0.1")
    post "/login", params: {password: "correct"}
    assert_response :too_many_requests

    fake_pecorino.drain!
    post "/login", params: {password: "correct"}
    assert_response :ok
  end

  test "allows 5 attempts, and another one after a while" do
    assert_throttled_after(5) { post "/login", params: {password: "wrong"} }
    travel 30.minutes
    post "/login", params: {password: "wrong"}
    assert_response :unauthorized
  end
end
```

### Preparing a throttle

`fake_pecorino.fill!` makes throttles refuse requests until you call `fake_pecorino.drain!`. There is no bucket behind this, so nothing can leak out of it: a filled throttle stays filled no matter how long your test takes, whether you move the time, or whether tokens get refunded. The throttles do not have to exist yet, and you do not need to know the capacity - so there is no reason to stub anything or to send lots of requests just to get to a 429:

```ruby
fake_pecorino.fill!                             # any throttle
fake_pecorino.fill!(key: /\Alogin-account:/)    # just some of them
fake_pecorino.fill!(key: /\Alogin/, leaving: 1) # one more token fits
fake_pecorino.fill! { post "/login" }           # drained after the block
fake_pecorino.drain!                            # they accept requests again, also takes a key:
```

If your code tries again when it gets refused, let the throttle open after a number of refusals. There is no need to wait for anything:

```ruby
fake_pecorino.fill!(key: "api", refusals: 2)
assert_equal :delivered, deliver_with_retries # Succeeds with the 3rd attempt
```

Every time your code finds the throttle blocked or full counts as a refusal, also if it only looks at the `state` of a bucket. If it does that in between the attempts call `drain!` from the stubbed `sleep` instead.

Your code should not actually sleep between the attempts in a test, so stub that. If it waits in another thread call `drain!` to let it through.

To test how a throttle recovers over time do not use `fill!`. Use it up with `assert_throttled_after`, and then `travel`. A throttle which was not filled this way, or was drained, behaves like it does in production.

To block a throttle right away, or for a specific duration, use `Pecorino::Block.set!`

### Finding out which throttles get used

If you would rather not repeat the keys in your tests ask for the throttles which something has touched. You can compare them, and fill them:

```ruby
janes = fake_pecorino.throttles_touched { log_in_as "jane" }
bobs = fake_pecorino.throttles_touched { log_in_as "bob" }
assert_equal ["login-ip:127.0.0.1"], (janes & bobs).keys # They only share the throttle for the IP

(janes - bobs).fill!
log_in_as "jane"
assert_response :too_many_requests
log_in_as "bob"
assert_response :ok
```

This is always a collection, so if there should be just one use `sole`. It is `Enumerable` and has `&`, `-`, `|`, `keys`, `fill!` and `drain!`. The throttles in it have a `key`, `capacity`, `level`, `blocked?`, `fill!` and `drain!`, and they show what the throttle is like now. The `level` only leaks when your test moves the time, and not because the test takes time. Once you have moved the time compare it using `assert_in_delta`:

```ruby
post "/refunded"
assert_equal 0, fake_pecorino.throttles_touched(key: /\Abudget:/).sole.level
```

Throttles which only got checked using `able_to_accept?` are included. A request which got refused by the first throttle never gets to the second one, so use a request that succeeds.

### Leaky buckets

All of this works for a `LeakyBucket` without a `Throttle` as well, and `assert_throttled_after` works with `fillup_conditionally`. There is no block though, so `assert_throttled` does not apply. Check whether the bucket got filled instead:

```ruby
assert_throttle_filled(key: "uploads") { 5.times { upload(file) } }
```

Do not check for `state.full?` or `fillup(1).full?` in your tests. A bucket starts to leak right away, so even 5 consecutive calls of `fillup(1)` do not add up to 5.

### Assertions

* `assert_throttled_after(5) { post "/login" }` checks that the block can be called 5 times, and gets refused the 6th time. The time stands still for the throttles during this, so it does not matter how slow your test is. If the refused call raises, the error gets rescued. Finding the throttle full with `able_to_accept?` counts as getting refused, if nothing was added to it in the same call.
* `assert_throttle_incremented(key:)` and `refute_throttle_incremented(key:)` check whether the throttle has accepted tokens in the block, or since the start of the test if there is no block. Requests which got refused do not count, tokens which have leaked out since do. A negative amount is not an increment, and does not undo one.
* `refute_any_throttles_incremented` checks that there was no increment whatsoever.
* `assert_throttle_filled(key:)` and `refute_throttle_filled(key:)` check whether the throttle got full at some point, no matter how much has leaked out since. How long your test takes makes no difference, only moving the time does.
* `assert_throttled(key:, block_for:)` and `refute_throttled(key:)` check whether there is a block in effect right now. `block_for:` is how much longer it has to last, within a second. Note that `able_to_accept?` does not set a block, `request` and `request!` do.

The `key:` can be a String, a Regexp, the throttle itself or a collection from `throttles_touched` - where all of the throttles have to match. If you use a String or a Regexp it has to match a throttle which was used at some point in the test, inside or outside of the block. Otherwise a typo in the key would make every `refute_` succeed. To check that something does not use a throttle at all, look at `throttles_touched`. If your calls cost more than one token use `requested:`, and to check the exact number of calls there is `times:`

```ruby
assert_throttle_incremented(key: "wallet", requested: 20) { wallet.withdraw(20) }
assert_throttle_incremented(key: "wallet", requested: 20, times: 2) { 2.times { wallet.withdraw(20) } }
```

This is the amount a single call has asked for, so two calls with 10 tokens are not a match for `requested: 20`. A `LeakyBucket#fillup` which overflows the bucket counts with the amount requested, also if the bucket was full already.

With RSpec you get matchers instead:

```ruby
expect { post "/login" }.to increment_throttle("login:127.0.0.1")
expect { wallet.withdraw(20) }.to increment_throttle("wallet").requesting(20).once
expect { get "/" }.not_to increment_any_throttles
expect { 5.times { upload(file) } }.to fill_throttle("uploads")
expect("login:127.0.0.1").to be_throttled.for(1.hour)
expect { post "/login" }.to be_throttled_after(5)
```

If an assertion fails the message will tell you what happened instead:

```
Expected throttle "login:127.0.0.1" to be incremented in the block, but it was not.
It was found to be blocked once, and nothing gets added while it is.
Throttles used in the block:
  "login:127.0.0.1": found blocked once
```

If a test fails for another reason, but some throttle has refused a request during the test, this gets added to the failure:

```
Expected response to be a <2XX: success>, but was a <429: Too Many Requests>

Pecorino has refused requests during this test:
  "login:127.0.0.1": accepted 1 token (5 times); refused 1 token (once) - the capacity is 5
```

A `fill!` for a throttle which was not used afterwards does not fail the test by itself, but if the test fails it gets mentioned as well:

```
Expected response to be a <429: too_many_requests>, but was a <200: OK>

`fill!` had no effect on throttle "lgoin:127.0.0.1", as nothing has used it since. Did you mean "login:127.0.0.1"?
Throttles used during this test:
  "login:127.0.0.1": accepted 1 token (once)
```

The assertions do not work for throttles with an explicit `adapter:`, as those will keep using it.

### Controlling the time

The throttles follow `travel_to`, `travel` and `freeze_time` from Rails and `Timecop`. There are also a few controls which only affect the throttles, and not `Time.now`:

* `fake_pecorino.travel!(duration)` moves the time, also backwards with a negative duration
* `fake_pecorino.freeze_time!` stops the time. It takes precedence over Rails and Timecop until you call `unfreeze_time!`
* `fake_pecorino.clear!` removes all the leaky buckets and blocks, and makes the assertions start from scratch

Leap seconds, NTP corrections and other changes of the system clock do not affect the throttles in your tests. A few things we can't solve for you:

* Tests take time and the buckets leak meanwhile, so a bucket which leaks quickly may accept more than its capacity. If your test goes right up to the limit freeze the time first, or use `fill!` or `assert_throttled_after`.
* `travel` and `travel_to` of Rails cut off the fraction of the second. If you travel by exactly `block_for` you may arrive just before the block ends. Buckets will also leak for up to a second less than you expect. Use `travel(duration, with_usec: true)` or `fake_pecorino.travel!`, and it will be exact.
* If the system clock changes after your test has replaced `Time.now`, but before anything has used Pecorino, that change looks the same as time travel.
* `retry_after` and `blocked_until` are based on `Time.now`. If that changes between getting a `Throttle::State` and looking at it they will be off, and `fake_pecorino.travel!` has no effect on a `State` you already hold.
* You can run tests in parallel threads, and each of them will have its own throttles. This also works in threads started by the test. But if the tests share a server or a thread pool we can't tell which of them a request belongs to, and will raise. Rails and Timecop also change `Time.now` for all of the threads, so use `fake_pecorino.travel!` there.

### Using the actual adapter

To test with the adapter of your application call `use_real_pecorino!`. `fake_pecorino` and the assertions are then not available. This applies to the entire test class or RSpec context and everything nested in it, where you can go back with `use_fake_pecorino!`:

```ruby
class WalletWithdrawalTest < ActiveSupport::TestCase
  use_real_pecorino!
end
```

Once the test ends `Pecorino.adapter` will be the same as before, also if your test has assigned another one.

With the actual adapter you are responsible for cleaning up. If your tests run in a transaction the database will do it for you, otherwise truncate the `pecorino_blocks` and `pecorino_leaky_buckets` tables. If you use Redis, make sure parallel test runners [each use a separate Redis database.](https://redis.io/docs/latest/commands/select/)

## Using cached throttles

If a throttle is triggered, Pecorino sets a "block" record for that throttle key. Any request to that throttle will fail until the block is lifted. If you are getting hammered by requests which are getting throttled, it might be a good idea to install a caching layer which will respond with a "rate limit exceeded" error even before hitting your database - until the moment when the block would be lifted. You can use any [ActiveSupport::Cache::Store](https://api.rubyonrails.org/classes/ActiveSupport/Cache/Store.html) to store your blocks. If you have a fast Rails cache configured, create a wrapped throttle:

```ruby
throttle = Pecorino::Throttle.new(key: "ip-#{the_request.ip}", capacity: 10, over_time: 2.seconds, block_for: 2.minutes)
cached_throttle = Pecorino::CachedThrottle.new(Rails.cache, throttle)
cached_throttle.request!
```

Note that the idea of using a cache store here is to avoid hitting the database when the block for your throttle is in effect. Therefore, if you are using something like [solid_cache](https://github.com/rails/solid_cache) you will be hitting the database regardless! A better approach is to have a [MemoryStore](https://api.rubyonrails.org/classes/ActiveSupport/Cache/MemoryStore.html) just for throttles - it will be local to your Rails process. This will avoid a database roundtrip once the process knows a particular throttle is being blocked at the moment:

```ruby
# in application.rb
config.pecorino_throttle_cache = ActiveSupport::Cache::MemoryStore.new

# in your controller

throttle = Pecorino::Throttle.new(key: "ip-#{the_request.ip}", capacity: 10, over_time: 2.seconds, block_for: 2.minutes)
cached_throttle = Pecorino::CachedThrottle.new(Rails.application.config.pecorino_throttle_cache, throttle)
cached_throttle.request!
```

## Using unlogged tables for reduced replication load (PostgreSQL)

Throttles and leaky buckets are transient resources. If you are using Postgres replication, it might be prudent to set the Pecorino tables to `UNLOGGED` which will exclude them from replication - and save you bandwidth and storage on your RR. To do so, add the following statements to your migration:

```ruby
ActiveRecord::Base.connection_pool.with_connection do |connection|
  connection.execute("ALTER TABLE pecorino_leaky_buckets SET UNLOGGED")
  connection.execute("ALTER TABLE pecorino_blocks SET UNLOGGED")
end
```

## Development

The databases for the tests run in Docker, on non-standard ports so that they do not clash with the ones you already have. CI uses the exact same setup.

```bash
$ bundle install
$ docker compose up --wait
$ bundle exec rake
```

To use other databases set `PECORINO_POSTGRES_URL`, `PECORINO_MYSQL_URL` and `PECORINO_REDIS_URL`. To test with a specific Rails version set `RAILS_VERSION`, for example `RAILS_VERSION="~> 7.2.0" bundle update`.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/julik/pecorino_mk2. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [code of conduct](https://github.com/julik/pecorino_mk2/blob/main/CODE_OF_CONDUCT.md).

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the Pecorino project's codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/julik/pecorino_mk2/blob/main/CODE_OF_CONDUCT.md).
