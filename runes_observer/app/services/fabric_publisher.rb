# frozen_string_literal: true

# Best-effort one-shot publisher for the WEB process: the ingest owns the
# long-lived subscription, but write actions from the UI (document uploaded,
# plan requested, card moved) must announce themselves on the fabric so the
# feed, the board and the agents see them. This keeps one lazy, mutex-guarded
# Runes::Transport connection and publishes through it; any failure drops the
# connection and returns false — a missing broker must never 500 an HTTP
# request, the packet simply does not appear on the bus.
#
# Connection settings follow the same precedence as the ingest: the active
# Connector profile (including TLS and credentials resolved from its
# RUNES_CONNECTOR_* password env var) wins over RUNES_MQTT_* env settings.
# Changing the active connector resets the cached connection on the next
# publish. When RUNES_OBSERVER_SIGN is enabled, outbound payloads are signed
# with the observer's Ed25519 identity so RUNES_REQUIRE_SIGNATURES=1 fleets
# accept UI-triggered prompts.
#
# `RUNES_OBSERVER_PUBLISH=off` disables publishing entirely (tests, read-only
# deployments).
class FabricPublisher
  class << self
    def enabled?
      ENV.fetch("RUNES_OBSERVER_PUBLISH", "on").casecmp("off").nonzero? && defined?(Runes::Transport) ? true : false
    end

    # @return [Boolean] true when the publish reached the transport
    def publish(topic, payload, retain: false)
      return false unless enabled?

      signed = sign_payload(payload)
      body = signed.is_a?(String) ? signed : JSON.generate(signed)
      mutex.synchronize do
        ensure_current_transport
        @transport.publish(topic.to_s, body, retain: retain)
        true
      end
    rescue StandardError => e
      drop_connection
      Rails.logger.warn("[observer] publish to #{topic} failed: #{e.class}: #{e.message}")
      false
    end

    # Settings for the transport matching the ingest's connector precedence.
    def connection_settings
      active = ConnectorManager.active_settings
      if active
        active.merge(client_id: "runes-observer-pub-#{Process.pid}")
      else
        settings = {
          host: ENV["RUNES_MQTT_HOST"].presence,
          port: ENV["RUNES_MQTT_PORT"].presence&.to_i,
          kind: ENV["RUNES_TRANSPORT"].presence,
          client_id: "runes-observer-pub-#{Process.pid}"
        }
        settings[:tls] = true if %w[1 true on yes].include?(ENV["RUNES_MQTT_TLS"].to_s.downcase)
        if ENV["RUNES_MQTT_USERNAME"].present?
          settings[:username] = ENV["RUNES_MQTT_USERNAME"]
          settings[:password] = ENV["RUNES_MQTT_PASSWORD"] if ENV["RUNES_MQTT_PASSWORD"].present?
        end
        settings.compact
      end
    rescue StandardError
      {
        kind: ENV["RUNES_TRANSPORT"].presence,
        host: ENV["RUNES_MQTT_HOST"].presence,
        port: ENV["RUNES_MQTT_PORT"].presence&.to_i,
        client_id: "runes-observer-pub-#{Process.pid}"
      }.compact
    end

    def drop_connection
      mutex.synchronize { disconnect_locked }
    end

    # Tests swap transports (inproc hub) or disable publishing.
    def reset!
      mutex.synchronize do
        disconnect_locked
        @settings_key = nil
        @signing_identity = nil
      end
    end

    private

    def ensure_current_transport
      settings = connection_settings
      key = %i[kind host port tls username password].map { |name| settings[name].to_s }
      if @settings_key != key
        disconnect_locked
        @settings_key = key
      end
      @transport ||= begin
        t = Runes::Transport.build(**settings)
        t.connect unless t.connected?
        t
      end
    end

    def disconnect_locked
      begin
        @transport&.disconnect
      rescue StandardError
        nil
      end
      @transport = nil
    end

    def signing_enabled?
      %w[1 true on yes].include?(ENV["RUNES_OBSERVER_SIGN"].to_s.strip.downcase)
    end

    def sign_payload(payload)
      return payload unless signing_enabled?

      unless defined?(Runes::Security::Envelope) && defined?(Runes::Security::Identity)
        raise "RUNES_OBSERVER_SIGN is enabled but Runes::Security is unavailable"
      end

      hash = payload.is_a?(Hash) ? payload.transform_keys(&:to_s) : payload
      return hash unless hash.is_a?(Hash)

      # Freshness fields (ts + nonce) are signed inside the envelope so a
      # fleet running RUNES_REQUIRE_FRESHNESS=1 accepts what the UI publishes.
      Runes::Security::Envelope.sign(hash, signing_identity, fresh: true)
    end

    def signing_identity
      @signing_identity ||= begin
        agent_id = ENV.fetch("RUNES_OBSERVER_AGENT_ID", "runes-observer").to_s.strip
        agent_id = "runes-observer" if agent_id.empty?
        dir = ENV.fetch("RUNES_OBSERVER_KEYS_DIR", "").strip
        Runes::Security::Identity.load_or_create(
          agent_id: agent_id,
          dir: dir.empty? ? nil : dir,
          key_env: "RUNES_OBSERVER_KEY"
        )
      end
    end

    def mutex
      @mutex ||= Mutex.new
    end
  end
end
