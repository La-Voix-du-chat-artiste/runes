require "test_helper"

# O1.5 acceptance: each detector has a fixture that fires it and one that
# must not.
class AlertDetectorTest < ActiveSupport::TestCase
  setup do
    Packet.delete_all
    Alert.delete_all
  end

  def packet(agent_id:, fingerprint:, signature_state: "unsigned", at: Time.current)
    payload = JSON.generate("agent_id" => agent_id)
    Packet.create!(topic: "runes/prompts", payload: payload, kind: "prompt", agent_id: agent_id,
                   occurred_at: at, received_at: at, payload_bytes: payload.bytesize,
                   signature_state: signature_state, key_fingerprint: fingerprint)
  end

  def test_impersonation_detector_fires_on_split_identity
    packet(agent_id: "writer", fingerprint: "aa")
    packet(agent_id: "writer", fingerprint: "bb")
    alerts = AlertDetector.call
    imp = alerts.select { |a| a.kind == "impersonation" }
    assert_equal 1, imp.size
    assert_equal "writer", imp.first.subject
    assert_equal "error", imp.first.severity
    assert_equal 1, imp.first.count
  end

  def test_impersonation_detector_does_not_fire_on_one_key
    packet(agent_id: "writer", fingerprint: "aa")
    packet(agent_id: "writer", fingerprint: "aa")
    alerts = AlertDetector.call
    assert_empty alerts.select { |a| a.kind == "impersonation" }
  end

  def test_signature_failure_detector_fires_and_dedupes
    packet(agent_id: "writer", fingerprint: "aa", signature_state: "invalid")
    packet(agent_id: "writer", fingerprint: "aa", signature_state: "invalid")
    packet(agent_id: "writer", fingerprint: "aa", signature_state: "verified")
    alerts = AlertDetector.call
    sig = alerts.select { |a| a.kind == "signature_failure" }
    assert_equal 1, sig.size
    assert_equal "writer", sig.first.subject
    assert_equal 2, sig.first.count, "two invalid packets, one deduped row"
  end

  def test_signature_failure_detector_ignores_verified_and_unsigned
    packet(agent_id: "writer", fingerprint: "aa", signature_state: "verified")
    packet(agent_id: "writer", fingerprint: nil, signature_state: "unsigned")
    alerts = AlertDetector.call
    assert_empty alerts.select { |a| a.kind == "signature_failure" }
  end

  def test_recent_cache_throttles_the_24h_scan
    previous = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    Rails.cache.clear

    packet(agent_id: "writer", fingerprint: "aa", signature_state: "invalid")
    AlertDetector.recent!
    assert_equal 1, Alert.find_by(kind: "signature_failure", subject: "writer").count

    packet(agent_id: "writer", fingerprint: "aa", signature_state: "invalid")
    AlertDetector.recent!
    assert_equal 1, Alert.find_by(kind: "signature_failure", subject: "writer").count,
                 "a second page view inside the interval reuses the cached run"

    Rails.cache.clear
    AlertDetector.recent!
    # A fresh scan recounts every invalid packet still inside the window (2),
    # which is added to the existing alert row (1 + 2).
    assert_equal 3, Alert.find_by(kind: "signature_failure", subject: "writer").count
  ensure
    Rails.cache = previous
  end
end
