# frozen_string_literal: true

# Structured audit trail for the observer's state-changing HTTP requests.
# Written to Rails.logger as one JSON object per line under the
# `[observer][audit]` tag, so it works with STDOUT logging in production and
# is easy to grep or ship to a log collector. Never logs credentials, request
# bodies, or uploaded content.
class AuditLog
  class << self
    def record(event, **fields)
      entry = { "at" => Time.current.utc.iso8601, "event" => event.to_s }
      fields.each { |key, value| entry[key.to_s] = value unless value.nil? }
      Rails.logger.info("[observer][audit] #{JSON.generate(entry)}")
      true
    rescue StandardError => e
      Rails.logger.warn("[observer] audit log failed: #{e.class}: #{e.message}")
      false
    end
  end
end
