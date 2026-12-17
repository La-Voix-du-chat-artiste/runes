# The ingest process: subscribes to the Runes fabric through the harness's
# own transport seam and records every packet. Runs outside the web process
# (`bin/runes-ingest` or `bin/rails runes:ingest`) and publishes its own
# health into IngestStatus so the UI can show whether the bus is being
# watched.
#
# It used to own an `mqtt` 0.7 client — MQTT 3.1.1 — while the fleet moved to
# MQTT 5. The observer therefore could not see `response_topic`,
# `correlation_id` or `user_properties` for the very messages its whole job
# is to explain, and it was a second, divergent MQTT implementation in a
# project that had just finished deleting one. Both problems have the same
# fix: read the bus the way the fleet writes it (doc5.md O0.1).
#
# Reconnection is deliberately layered, not duplicated:
#   * a transient drop is the transport's business — MQTT 5 re-subscribes on
#     its own and tells us through `on_health`, which we mirror into
#     IngestStatus and into the retained-replay dedupe window;
#   * a drop that outlasts DISCONNECT_GRACE_S is ours: we raise, the run loop
#     rebuilds the whole transport with exponential backoff, and the process
#     cannot end up "connected" forever against a broker that is gone.
class FabricIngest
  # Raised when the ingest is about to join a shared subscription group and so
  # silently become a consumer of work it cannot do (see #assert_not_a_worker!).
  class WorkGroupRefusal < StandardError; end

  # Raised when the harness transport is not on the load path at all: a
  # configuration mistake, and one worth naming precisely (see
  # config/initializers/runes_transport.rb).
  class MissingTransport < StandardError; end

  # Raised from the wait loop when ingest_statuses.connector_epoch moved:
  # the operator activated a different MQTT connector from the UI
  # (ConnectorManager.activate!), so the transport is rebuilt against the new
  # broker without the outage backoff — a deliberate switch is not a failure.
  class ConnectorChanged < StandardError; end

  DEFAULT_TOPIC = "runes/#"
  # MQTT wildcards never match topics that start with `$`, so the A2A
  # discovery/task space needs its own subscription.
  A2A_TOPIC = "$a2a/#"
  MAX_BACKOFF = 30
  INITIAL_BACKOFF = 1
  # Retention used to run only from the packet path, so an idle broker (or a
  # wedged ingest) meant nothing was ever pruned. This thread makes pruning a
  # property of the process rather than of the traffic (doc5.md O5-6).
  PRUNE_INTERVAL_S = 900
  # How long the transport may stay down before we rebuild it ourselves.
  DISCONNECT_GRACE_S = 60
  POLL_INTERVAL_S = 0.25

  # The prefix that turns a subscription into a *work group* member. The
  # observer must never use it: see #assert_not_a_worker!.
  WORK_GROUP_PREFIX = "$share/".freeze

  attr_reader :host, :port, :topic, :transport_kind
  # The live transport, once connected. Read-only: it exists so an operator
  # (or a test) can ask what the ingest is actually attached to when the
  # database is too busy to record the answer in IngestStatus.
  attr_reader :transport
  attr_reader :journal_tail

  def initialize(host: IngestStatus.default_host,
                 port: IngestStatus.default_port,
                 topic: DEFAULT_TOPIC,
                 logger: Rails.logger,
                 transport_kind: nil,
                 transport_factory: nil,
                 journal_tail: :auto,
                 poll_interval: POLL_INTERVAL_S,
                 backoff: INITIAL_BACKOFF,
                 disconnect_grace: DISCONNECT_GRACE_S)
    @host = host
    @port = port
    @topic = topic
    @logger = logger
    @stopping = false
    @transport = nil
    @poll_interval = poll_interval
    @backoff = backoff
    @disconnect_grace = disconnect_grace
    @transport_kind = transport_kind || ENV["RUNES_OBSERVER_TRANSPORT"] || ENV["RUNES_TRANSPORT"]
    # Test seam: a factory lets a test drive the loop with a scripted
    # transport (or a real inproc hub) without a broker.
    @transport_factory = transport_factory || method(:default_transport)
    # :auto reads the environment (see JournalTail.build); nil/false disables.
    @journal_tail = journal_tail == :auto ? JournalTail.build(logger: @logger) : journal_tail
    @attempts = 0
    # The connector_epoch this transport was built against; nil until the
    # first connect (see #connect_and_consume).
    @seen_epoch = nil
    # Cached active-connector settings. Deliberately NOT read from the DB
    # before the subscription is registered: under a locked database a read
    # blocks for the busy timeout and would delay the subscribe past messages
    # published in the meantime (FabricIngestLockTest). The cache is refreshed
    # only where a DB read is already safe — in the wait loop's epoch check
    # and in the ConnectorChanged handler.
    @connector_settings = nil
    @pending_connector_settings = nil
    # Loaded once after the first subscription is live (so a locked database
    # cannot delay the subscribe); a differing active profile then triggers a
    # deliberate rebuild onto the configured connector.
    @initial_connector_loaded = false
  end

  def run
    start_pruner
    start_journal_tail
    delay = @backoff
    until @stopping
      begin
        @attempts += 1
        IngestStatus.bump_reconnects! if @attempts > 1
        connect_and_consume
        delay = @backoff
      rescue Interrupt
        break
      rescue ConnectorChanged
        # A deliberate connector switch: close the old transport FIRST (or it
        # would keep its subscription and keep recording the old broker beside
        # the new one), then rebuild immediately without outage backoff.
        disconnect
        @connector_settings = @pending_connector_settings
        log "active connector changed (epoch #{current_connector_epoch}): rebuilding transport"
        @attempts = 0
        delay = @backoff
        next
      rescue StandardError, LoadError => e
        disconnect
        # LoadError is a ScriptError, not a StandardError: `mqtt311`'s lazy
        # `require "mqtt"` (a gem this app deliberately does not declare)
        # would otherwise kill the process instead of being retried and said
        # out loud.
        IngestStatus.mark_disconnected!("#{e.class}: #{e.message}")
        log "ingest error: #{e.class}: #{e.message}"
        log missing_dependency_hint(e)
      end
      break if @stopping

      log "reconnecting in #{delay}s"
      sleep delay
      delay = [delay * 2, MAX_BACKOFF].min
    end
  ensure
    stop_pruner
    stop_journal_tail
    disconnect
    IngestStatus.mark_disconnected!("stopped")
  end

  # Called from a signal trap: drops the transport so the wait loop ends.
  def stop
    @stopping = true
    stop_pruner
    stop_journal_tail
    disconnect
  end

  # A timer thread independent of the message path. Public so a test can start
  # it without a broker.
  def start_pruner
    return @pruner if @pruner&.alive?

    interval = ENV.fetch("RUNES_OBSERVER_PRUNE_INTERVAL_S", PRUNE_INTERVAL_S.to_s).to_f
    return nil unless interval.positive?

    @pruner = Thread.new do
      loop do
        sleep interval
        break if @stopping

        prune_once!
      end
    end
    @pruner.name = "runes-ingest-pruner" if @pruner.respond_to?(:name=)
    @pruner.report_on_exception = false if @pruner.respond_to?(:report_on_exception=)
    @pruner
  end

  def stop_pruner
    @pruner&.kill
    @pruner = nil
  end

  # Tailing the harness journal is a timer thread for the same reason pruning
  # is: it must not depend on the broker being reachable (doc5.md O0.7). The
  # history it recovers is exactly the history a broker outage loses.
  def start_journal_tail
    @journal_tail&.start
  end

  def stop_journal_tail
    @journal_tail&.stop
  end

  # One pruning pass; never raises into the caller (a locked database must not
  # take the ingest down).
  def prune_once!
    deleted = 0
    begin
      deleted = PacketRecorder.prune!
    rescue StandardError => e
      @logger.warn("[observer] prune failed: #{e.class}: #{e.message}") if @logger.respond_to?(:warn)
    end
    begin
      AlertDetector.recent!
    rescue StandardError => e
      @logger.warn("[observer] alert refresh failed: #{e.class}: #{e.message}") if @logger.respond_to?(:warn)
    end
    deleted
  end

  private

  # The one dependency this app leaves to the user's judgement: the mqtt311
  # adapter needs the `mqtt` gem, which the observer does not declare because
  # mqtt5 (hand-rolled, properties) and inproc (no broker) need no gem at all.
  def missing_dependency_hint(error)
    return nil unless error.is_a?(LoadError) && error.message.to_s.include?("mqtt")

    "the mqtt311 adapter needs the mqtt gem: add `gem \"mqtt\", \"~> 0.7\"` to " \
      "runes_observer/Gemfile (or use RUNES_TRANSPORT=mqtt5 / inproc, which need nothing)"
  end

  def default_transport(kind:, host:, port:, client_id:, **extra)
    unless defined?(Runes::Transport)
      raise MissingTransport,
            "Runes::Transport is not loaded: point RUNES_HARNESS_LIB at a harness checkout"
    end

    Runes::Transport.build(kind: kind, host: host, port: port, client_id: client_id,
                           on_health: method(:on_transport_health), **extra)
  end

  def connect_and_consume
    # An active Connector row overrides the constructor/env settings; with no
    # active row the ingest behaves exactly as before connectors existed. The
    # settings come from the CACHE (see #initialize), never from a DB read
    # here: the subscription must register before any database access, or a
    # locked database would delay the subscribe past messages published in
    # the meantime (FabricIngestLockTest).
    connector_settings = @connector_settings || {}
    host = connector_settings[:host] || @host
    port = connector_settings[:port] || @port
    kind = connector_settings[:kind].presence || @transport_kind
    @host, @port, @transport_kind = host, port, kind

    transport_options = {
      kind: kind, host: host, port: port,
      client_id: "runes-observer-#{Process.pid}"
    }
    %i[tls username password].each do |key|
      transport_options[key] = connector_settings[key] if connector_settings.key?(key)
    end
    transport = @transport_factory.call(**transport_options)
    @transport = transport
    transport.connect unless transport.connected?
    warn_if_process_local(transport)
    transport.subscribe(@topic) { |message| consume(message) }
    transport.subscribe(A2A_TOPIC) { |message| consume(message) }
    assert_not_a_worker!(transport)
    PacketRecorder.reset_heartbeat!
    PacketRecorder.begin_session!
    # First DB access happens only now, after the subscription is live — same
    # ordering the health write always had.
    @seen_epoch = current_connector_epoch
    unless @initial_connector_loaded
      @initial_connector_loaded = true
      active = safe_active_settings
      if active != @connector_settings && active != connector_settings
        @pending_connector_settings = active
        raise ConnectorChanged, "initial active connector differs from env settings"
      end
      @connector_settings = active
    end
    IngestStatus.mark_connected!(host: host, port: port, transport: transport.name)
    log "subscribed to #{@topic} and #{A2A_TOPIC} on #{host}:#{port} via #{transport.describe}"

    wait_until_stopped(transport)
    raise Runes::Transport::Error, "#{transport.describe} disconnected" unless @stopping
  end

  # The observer is a *witness*, never a worker (doc5.md O0.6).
  #
  # Since O0.1 the observer subscribes through the same API as the agents, and
  # `subscribe(filter, group:)` is one copy-paste away from something much
  # worse than a bug: on MQTT 5 the broker delivers each message in a shared
  # group to exactly ONE member, so an observer that joined
  # `$share/runes-prompts/runes/prompts` would silently *eat prompts* that no
  # agent would ever run — and it has no worker pool to run them. A comment
  # cannot fail; this can.
  def assert_not_a_worker!(transport)
    grouped = transport.subscriptions.select do |subscription|
      subscription.group || subscription.filter.to_s.start_with?(WORK_GROUP_PREFIX)
    end
    return transport if grouped.empty?

    filters = grouped.map { |s| s.group ? "#{s.filter} (group #{s.group})" : s.filter }
    raise WorkGroupRefusal,
          "the observatory subscribed as a work-group member (#{filters.join(', ')}): " \
          "on MQTT 5 that would steal messages from the agents that must run them. " \
          "Subscribe to the plain topic, never with group: / $share/."
  end

  # inproc is a hub inside this process: perfectly good for an embedded
  # publisher or a test, and completely deaf to a broker-based fleet. Saying
  # so once at startup beats an observer that looks alive and sees nothing.
  def warn_if_process_local(transport)
    return unless transport.name.to_s.match?(/inprocess/i)
    return if @transport_kind.to_s.strip.downcase.start_with?("inproc")

    log "WARNING: transport fell back to inproc, which only sees messages published " \
        "inside this process; set RUNES_TRANSPORT=mqtt5 (or mqtt311) to watch a broker"
  end

  # The transport reports its own health (MQTT 5 reconnects and re-subscribes
  # under us). Mirroring it into IngestStatus is what keeps "connected" honest
  # between our connect and our disconnect.
  def on_transport_health(event, details = {})
    case event
    when :disconnected
      IngestStatus.mark_disconnected!("transport disconnected (#{details[:reason] || "unknown"})")
    when :reconnected, :connected
      # A reconnect the adapter handled itself still counts as one: the number
      # exists to show how choppy the link is, not who fixed it.
      IngestStatus.bump_reconnects! if event == :reconnected
      IngestStatus.mark_connected!(host: @host, port: @port, transport: @transport&.name)
      # The adapter replays every retained message after re-subscribing;
      # without reopening the dedupe window a long outage would store each
      # retained card twice.
      PacketRecorder.begin_session!
    end
  rescue StandardError => e
    @logger.warn("[observer] health mirror failed: #{e.class}: #{e.message}") if @logger.respond_to?(:warn)
    nil
  end

  # Stay alive while the transport is up. Between polls the adapter's own
  # reader thread is doing the work; this loop exists so the process does not
  # exit and so a permanent outage still reaches the backoff path.
  def wait_until_stopped(transport)
    down_since = nil
    until @stopping
      # A connector activated from the UI bumps the epoch; rebuild the
      # transport against the new broker instead of waiting out the grace.
      # The new settings are read HERE (after the subscription is live) and
      # handed to the rebuild via @pending_connector_settings.
      if connector_epoch_changed?
        @pending_connector_settings = safe_active_settings
        raise ConnectorChanged, "connector epoch moved"
      end

      if transport.connected?
        down_since = nil
      else
        down_since ||= monotonic
        if @disconnect_grace.to_f.positive? && monotonic - down_since > @disconnect_grace.to_f
          raise Runes::Transport::Error,
                "#{transport.describe} has been down for more than #{@disconnect_grace}s"
        end
      end
      sleep @poll_interval
    end
  end

  def current_connector_epoch
    IngestStatus.current.connector_epoch
  rescue StandardError
    0
  end

  def connector_epoch_changed?
    !@seen_epoch.nil? && current_connector_epoch != @seen_epoch
  rescue StandardError
    false
  end

  def safe_active_settings
    ConnectorManager.active_settings
  rescue StandardError
    nil
  end

  # One bad message (non-UTF-8 bytes, a locked DB, a schema surprise) must
  # not tear down the subscription: the broker would replay every retained
  # message on reconnect and the process would spin forever, duplicating
  # rows. Count it, log it, drop it, keep the connection.
  def consume(message)
    PacketRecorder.record(topic: message.topic, payload: message.payload,
                          retained: message.retain, qos: message.qos,
                          properties: message.properties)
  rescue StandardError => e
    IngestStatus.bump_dropped!
    log "dropped #{message.topic.inspect}: #{e.class}: #{e.message}"
    nil
  end

  def disconnect
    @transport&.disconnect
  rescue StandardError
    nil
  ensure
    @transport = nil
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def log(message)
    @logger.info("[observer] #{message}")
  end
end
