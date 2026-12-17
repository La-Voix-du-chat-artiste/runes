class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # PR-3 (OBSERVATORY_ROADMAP.md): writes are FAIL-CLOSED. Every non-GET
  # route requires RUNES_OBSERVER_TOKEN (Bearer or HTTP Basic password) unless
  # the deployment explicitly opts into local, unauthenticated writes with
  # RUNES_OBSERVER_ALLOW_INSECURE_WRITES=1 (useful for a trusted localhost
  # demo). GET/HEAD stay open so the pages remain readable.
  prepend_before_action :require_observer_token
  # A valid Bearer/Basic token is not forgeable by a cross-site form (the
  # browser cannot attach an Authorization header cross-origin), so token-
  # authenticated API writes do not also need a CSRF token. Browser form
  # writes still send the normal Rails CSRF token.
  skip_before_action :verify_authenticity_token, if: :valid_observer_token_present?
  after_action :audit_state_change

  # Shared by controllers (stats) and views (the top-bar pill); memoized per
  # request on the same ivar the view helper used to use.
  helper_method :ingest_status, :observed_packet_count, :observed_agent_count

  private

  def require_observer_token
    return if request.get? || request.head?

    token = ENV["RUNES_OBSERVER_TOKEN"].to_s
    if token.empty?
      return if insecure_writes_allowed?

      render plain: "forbidden: writes are disabled until RUNES_OBSERVER_TOKEN is set " \
                    "(or RUNES_OBSERVER_ALLOW_INSECURE_WRITES=1 for a trusted local demo)",
             status: :forbidden
      return
    end
    return if valid_observer_token_present?(token)

    # Advertise Basic too: a browser then prompts for credentials and sends
    # them on the UI's own forms/fetches, making the gated UI usable.
    response.headers["WWW-Authenticate"] = 'Basic realm="runes-observer", Bearer realm="runes-observer"'
    render plain: "unauthorized: send RUNES_OBSERVER_TOKEN as a bearer token or Basic password",
           status: :unauthorized
  end

  # Every non-GET request leaves a structured audit line: who (auth mode),
  # what route, and the outcome status. Bodies and headers are never logged.
  def audit_state_change
    return if request.get? || request.head?

    AuditLog.record("http_write",
                    method: request.request_method,
                    controller: controller_path,
                    action: action_name,
                    path: request.path,
                    status: response.status,
                    actor: audit_actor,
                    remote_ip: request.remote_ip,
                    request_id: request.request_id)
  end

  def audit_actor
    token = ENV["RUNES_OBSERVER_TOKEN"].to_s
    return(insecure_writes_allowed? ? "insecure-open" : "none") if token.empty?

    auth = request.headers["Authorization"].to_s
    return "none" unless valid_observer_token_present?(token)

    auth.start_with?("Bearer ") ? "bearer" : "basic"
  end

  def insecure_writes_allowed?
    %w[1 true on yes].include?(ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"].to_s.strip.downcase)
  end

  def valid_observer_token_present?(token = ENV["RUNES_OBSERVER_TOKEN"].to_s)
    return false if token.empty?

    auth = request.headers["Authorization"].to_s
    if auth.start_with?("Bearer ")
      provided = auth.delete_prefix("Bearer ")
      return ActiveSupport::SecurityUtils.secure_compare(provided, token)
    end
    if auth.start_with?("Basic ")
      require "base64"
      _user, pass = Base64.decode64(auth.sub(/\ABasic /, "")).split(":", 2)
      return false if pass.nil?

      return ActiveSupport::SecurityUtils.secure_compare(pass, token)
    end
    false
  end

  def ingest_status
    @ingest_status ||= IngestStatus.current
  end

  # The layout footer and the dashboard both want these totals; memoizing
  # them here removes the duplicate COUNT(*) per page (O5-7).
  def observed_packet_count
    @observed_packet_count ||= Packet.count
  end

  def observed_agent_count
    @observed_agent_count ||= Agent.count
  end

  # Packets per minute for the last N minutes, for any scope. A gap is a zero,
  # not a missing bar: "the fleet went quiet" is information, and it should
  # look like it. Shared by the dashboard (all traffic) and the security page
  # (refusals only).
  def packet_volume(scope = Packet.all, minutes: 30)
    window_start = minutes.minutes.ago.beginning_of_minute
    counts = scope.where("occurred_at >= ?", window_start)
                  .group("strftime('%Y-%m-%d %H:%M', occurred_at)").count

    (0...minutes).map do |offset|
      slot = window_start + offset.minutes
      { at: slot, count: counts[slot.strftime("%Y-%m-%d %H:%M")].to_i }
    end
  end
end
