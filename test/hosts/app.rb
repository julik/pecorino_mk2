# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "rails"
require "active_record/railtie"
require "action_controller/railtie"
require "pecorino_mk2"

class HostApp < Rails::Application
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.hosts.clear
  routes.append { post "/login", to: "logins#create" }
end

REAL_ADAPTER = Pecorino::Adapters::MemoryAdapter.new
Pecorino.adapter = REAL_ADAPTER

# Gets created before any test starts, the way a constant in a model would
BOOT_THROTTLE = Pecorino::Throttle.new(key: "boot", capacity: 1, over_time: 60)

HostApp.initialize!

# Same as in the README
class LoginsController < ActionController::Base
  skip_forgery_protection
  rescue_from(Pecorino::Throttle::Throttled) { head :too_many_requests }

  def create
    throttle = Pecorino::Throttle.new(key: "login:#{request.remote_ip}", capacity: 5, over_time: 1.hour)
    return head(:too_many_requests) unless throttle.able_to_accept?
    return head(:ok) if params[:password] == "correct"
    throttle.request!
    head :unauthorized
  end
end
