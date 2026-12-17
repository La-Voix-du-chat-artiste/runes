require "test_helper"
require "tmpdir"
require "stringio"

# Slice 3 / PR-3 + hardening: writes are fail-closed. Without a token every
# non-GET route is 403 unless RUNES_OBSERVER_ALLOW_INSECURE_WRITES=1; with a
# token every non-GET route requires Bearer or Basic (constant-time compare).
# GET stays open.
class TokenAuthTest < ActionDispatch::IntegrationTest
  setup do
    @tmp = Dir.mktmpdir("runes-workspace")
    FileUtils.mkdir_p(File.join(@tmp, "docs", "epics"))
    @old_ws = ENV["RUNES_OBSERVER_WORKSPACE"]
    @old_token = ENV["RUNES_OBSERVER_TOKEN"]
    @old_insecure = ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"]
    ENV["RUNES_OBSERVER_WORKSPACE"] = @tmp
    ENV.delete("RUNES_OBSERVER_TOKEN")
    ENV.delete("RUNES_OBSERVER_ALLOW_INSECURE_WRITES")
    MissionStore.reset_cache!
  end

  teardown do
    ENV["RUNES_OBSERVER_WORKSPACE"] = @old_ws
    restore_env("RUNES_OBSERVER_TOKEN", @old_token)
    restore_env("RUNES_OBSERVER_ALLOW_INSECURE_WRITES", @old_insecure)
    MissionStore.reset_cache!
    FileUtils.remove_entry(@tmp)
  end

  test "without a token configured, writes are disabled by default (fail closed)" do
    post plan_epics_path, params: { body: "# Blocked epic\n\nbody" }
    assert_response :forbidden
    assert_empty MissionStore.epics

    get plan_path
    assert_response :success
  end

  test "insecure writes require the explicit local opt-in" do
    ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"] = "1"

    post plan_epics_path, params: { body: "# Local epic\n\nbody" }
    assert_response :redirect
    assert_equal 1, MissionStore.epics.size
  end

  test "with a token, POST without credentials is 401 and GET stays open" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"

    post plan_epics_path, params: { body: "# Nope\n" }
    assert_response :unauthorized
    assert_equal 'Basic realm="runes-observer", Bearer realm="runes-observer"',
                 response.headers["WWW-Authenticate"]

    get plan_path
    assert_response :success

    # an existing write route is gated too
    post ack_alert_path(1)
    assert_response :unauthorized
  end

  test "a token still wins over the insecure-writes opt-in" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"
    ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"] = "1"

    post plan_epics_path, params: { body: "# Nope\n" }
    assert_response :unauthorized
  end

  test "bearer token authorizes the write" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"

    post plan_epics_path, params: { body: "# Authorized epic\n\nbody" },
         headers: { "Authorization" => "Bearer s3cret" }
    assert_response :redirect
    assert File.exist?(File.join(@tmp, "docs", "epics", "E-1-authorized-epic.md"))
  end

  test "http basic with the token as password authorizes the write" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"
    basic = "Basic #{["operator:s3cret"].pack("m0")}"

    post plan_epics_path, params: { body: "# Basic epic\n" },
         headers: { "Authorization" => basic }
    assert_response :redirect
  end

  test "a wrong token is 401" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"

    post plan_epics_path, params: { body: "# Nope\n" },
         headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized

    post plan_epics_path, params: { body: "# Nope\n" },
         headers: { "Authorization" => "Basic #{["operator:wrong"].pack("m0")}" }
    assert_response :unauthorized
  end

  test "a valid token bypasses CSRF protection for API writes" do
    ENV["RUNES_OBSERVER_TOKEN"] = "s3cret"
    previous = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true

    post plan_epics_path, params: { body: "# CSRF API epic\n" },
         headers: { "Authorization" => "Bearer s3cret" }
    assert_response :redirect

    post plan_epics_path, params: { body: "# No auth\n" }
    assert_response :unauthorized

    post plan_epics_path, params: { body: "# Bad bearer\n" },
         headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized
  ensure
    ActionController::Base.allow_forgery_protection = previous unless previous.nil?
  end

  test "state-changing requests leave a structured audit line without secrets" do
    ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"] = "1"
    io = StringIO.new
    previous = Rails.logger
    Rails.logger = ActiveSupport::TaggedLogging.new(Logger.new(io))

    post plan_epics_path, params: { body: "# Audited epic\n", secret: "do-not-log" }
    assert_response :redirect

    line = io.string.lines.find { |l| l.include?("[observer][audit]") }
    assert line, "expected an audit log line"
    entry = JSON.parse(line[/\{.*\}/])
    assert_equal "http_write", entry["event"]
    assert_equal "POST", entry["method"]
    assert_equal "plan", entry["controller"]
    assert_equal "create_epic", entry["action"]
    assert_equal 302, entry["status"]
    assert_equal "insecure-open", entry["actor"]
    refute_includes line, "do-not-log"
  ensure
    Rails.logger = previous if previous
  end

  private

  def restore_env(key, value)
    value.nil? ? ENV.delete(key) : ENV[key] = value
  end
end
