require "test_helper"
require "tmpdir"

# The web process's best-effort publisher: one lazy transport, publishes
# through it, and never raises — a missing broker returns false.
class FabricPublisherTest < ActiveSupport::TestCase
  setup do
    @old_transport = ENV["RUNES_TRANSPORT"]
    @old_publish = ENV["RUNES_OBSERVER_PUBLISH"]
    @old_sign = ENV["RUNES_OBSERVER_SIGN"]
    @old_keys_dir = ENV["RUNES_OBSERVER_KEYS_DIR"]
    @old_agent_id = ENV["RUNES_OBSERVER_AGENT_ID"]
    @old_key = ENV["RUNES_OBSERVER_KEY"]
    ENV["RUNES_TRANSPORT"] = "inproc"
    ENV["RUNES_OBSERVER_PUBLISH"] = "on"
    ENV.delete("RUNES_OBSERVER_SIGN")
    ENV.delete("RUNES_OBSERVER_KEY")
    Connector.delete_all
    FabricPublisher.reset!
  end

  teardown do
    FabricPublisher.reset!
    ENV["RUNES_TRANSPORT"] = @old_transport
    ENV["RUNES_OBSERVER_PUBLISH"] = @old_publish
    restore_env("RUNES_OBSERVER_SIGN", @old_sign)
    restore_env("RUNES_OBSERVER_KEYS_DIR", @old_keys_dir)
    restore_env("RUNES_OBSERVER_AGENT_ID", @old_agent_id)
    restore_env("RUNES_OBSERVER_KEY", @old_key)
    Connector.delete_all
  end

  test "publish delivers to an inproc subscriber in the same process" do
    received = Queue.new
    listener = Runes::Transport.build(kind: "inproc")
    listener.connect
    listener.subscribe("runes/docs/added") { |msg| received << msg.payload }

    assert FabricPublisher.publish("runes/docs/added", { "sha" => "a" * 64 })

    payload = JSON.parse(received.pop)
    assert_equal "a" * 64, payload["sha"]
  ensure
    listener.disconnect
  end

  test "a string payload is published verbatim, not JSON-quoted" do
    received = Queue.new
    listener = Runes::Transport.build(kind: "inproc")
    listener.connect
    listener.subscribe("runes/raw") { |msg| received << msg.payload }

    assert FabricPublisher.publish("runes/raw", "raw bytes")
    assert_equal "raw bytes", received.pop
  ensure
    listener.disconnect
  end

  test "publish is a no-op when disabled" do
    ENV["RUNES_OBSERVER_PUBLISH"] = "off"
    assert_not FabricPublisher.enabled?
    assert_not FabricPublisher.publish("runes/docs/added", {})
  end

  test "a failing transport returns false and drops the connection, never raises" do
    # Point at a port nothing listens on with mqtt5 forced: connect fails.
    ENV["RUNES_TRANSPORT"] = "mqtt5"
    ENV["RUNES_MQTT_PORT"] = "1"
    FabricPublisher.reset!

    assert_not FabricPublisher.publish("runes/docs/added", {})
  ensure
    ENV.delete("RUNES_MQTT_PORT")
  end

  test "connection settings prefer the active connector and include TLS/auth" do
    ENV["RUNES_CONNECTOR_PUB_PW"] = "pw-from-env"
    Connector.create!(name: "pub", host: "broker.example", port: 8883, transport: "mqtt5",
                      tls: true, username: "observer", password_env: "RUNES_CONNECTOR_PUB_PW",
                      active: true)

    settings = FabricPublisher.connection_settings
    assert_equal "broker.example", settings[:host]
    assert_equal 8883, settings[:port]
    assert_equal "mqtt5", settings[:kind]
    assert_equal true, settings[:tls]
    assert_equal "observer", settings[:username]
    assert_equal "pw-from-env", settings[:password]
    assert_match(/\Arunes-observer-pub-/, settings[:client_id])
  ensure
    ENV.delete("RUNES_CONNECTOR_PUB_PW")
  end

  test "RUNES_OBSERVER_SIGN produces a fresh verifiable envelope" do
    dir = Dir.mktmpdir("runes-pub-keys-")
    ENV["RUNES_OBSERVER_SIGN"] = "1"
    ENV["RUNES_OBSERVER_KEYS_DIR"] = dir
    ENV["RUNES_OBSERVER_AGENT_ID"] = "runes-observer"
    FabricPublisher.reset!

    received = Queue.new
    listener = Runes::Transport.build(kind: "inproc")
    listener.connect
    listener.subscribe("runes/prompts") { |msg| received << msg.payload }

    assert FabricPublisher.publish("runes/prompts", { "prompt" => "hi", "request_id" => "r1" })

    signed = JSON.parse(received.pop)
    assert signed["sig"].present?
    assert_equal "ed25519", signed["alg"]
    assert signed["kid"].present?
    assert_kind_of Integer, signed["ts"]
    assert signed["nonce"].present?

    identity = Runes::Security::Identity.load_or_create(agent_id: "runes-observer", dir: dir)
    store = Runes::Security::TrustStore.new
    store.add("runes-observer", identity.public_key_pem)
    verified = Runes::Security::Envelope.verify!(signed, store, require_fresh: true)
    assert_equal "hi", verified["prompt"]
  ensure
    listener&.disconnect
    FileUtils.remove_entry(dir) if dir && Dir.exist?(dir)
  end

  private

  def restore_env(key, value)
    value.nil? ? ENV.delete(key) : ENV[key] = value
  end
end
