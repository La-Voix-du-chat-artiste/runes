# frozen_string_literal: true

# A named MQTT broker profile (docs/WORKSPACE_PLAN.md slice 2B). At most one
# row is active; the active one is what the ingest process subscribes through
# (when no row is active, the ingest falls back to the RUNES_MQTT_* env vars,
# so a fresh install behaves exactly as before connectors existed).
class Connector < ApplicationRecord
  TRANSPORTS = %w[auto mqtt5 mqtt311 inproc].freeze

  validates :name, presence: true, uniqueness: true
  validates :host, presence: true
  validates :port, numericality: { only_integer: true, in: 1..65_535 }
  validates :transport, inclusion: { in: TRANSPORTS }
  # A connector must not be able to read an arbitrary environment variable
  # and ship it to an operator-supplied broker as a password. Secrets are
  # addressed only through the dedicated RUNES_CONNECTOR_* namespace.
  validates :password_env, format: { with: /\ARUNES_CONNECTOR_[A-Z0-9_]+\z/,
                                     message: "must be a RUNES_CONNECTOR_* variable name" },
                           allow_blank: true

  scope :active, -> { where(active: true) }

  # Single-active invariant: setting a row active deactivates every other row
  # in the same transaction, regardless of whether the change came from the
  # activate button or a direct model write.
  before_save :deactivate_other_connectors, if: :active?
  after_save :bump_connector_epoch, if: :connector_bus_changed?
  before_destroy { @was_active = active? }
  after_destroy :bump_connector_epoch, if: -> { @was_active }

  # Fields that define the broker connection. A change to any of them on the
  # active connector (or a change of which row is active) must make the
  # ingest rebuild its transport.
  BUS_FIELDS = %w[active host port transport tls client_id username password_env].freeze

  def connector_bus_changed?
    (saved_change_to_active? && active?) ||
      (active? && (saved_change_to_active? || (saved_changes.keys & BUS_FIELDS).any?)) ||
      (saved_change_to_active? && !active?)
  end

  def probe_label
    return "never probed" if last_probe_at.nil?

    "#{last_probe_state.presence || 'unknown'} · #{last_probe_at.strftime('%H:%M:%S')}"
  end

  private

  def deactivate_other_connectors
    scope = self.class.where(active: true)
    scope = scope.where.not(id: id) if persisted?
    scope.update_all(active: false)
  end

  def bump_connector_epoch
    status = IngestStatus.current
    status.update_columns(connector_epoch: status.connector_epoch.to_i + 1,
                          updated_at: Time.current)
  rescue StandardError => e
    Rails.logger.warn("[observer] connector epoch bump failed: #{e.class}: #{e.message}")
  end
end
