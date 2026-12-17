# doc5.md O1.5 — the alert list and the ack. Read-only except the ack, which
# is the one write an operator makes ("I have seen this").
class AlertsController < ApplicationController
  def index
    # Refresh the 24h detectors through the short cache window; the ingest
    # pruner also calls this so alerts stay current without page views.
    AlertDetector.recent!
    @alerts = Alert.recent_first.limit(100).to_a
    @unacked = Alert.unacknowledged.count
  end

  def ack
    alert = Alert.find(params[:id])
    alert.acknowledge!
    redirect_to alerts_path, notice: "Acknowledged #{alert.kind} on #{alert.subject}"
  end
end
