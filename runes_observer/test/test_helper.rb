ENV["RAILS_ENV"] ||= "test"
# Writes are fail-closed by default. The legacy controller/flow tests below
# exercise write routes without credentials; set the explicit local opt-in so
# they keep testing the feature, while TokenAuthTest deletes it to assert the
# fail-closed default.
ENV["RUNES_OBSERVER_ALLOW_INSECURE_WRITES"] = "1"
# Tests must never tail the developer's real harness journal: it exists in
# this checkout, and a background tail inserting rows would make counts and
# ordering depend on whatever the last local run wrote. JournalTailTest builds
# its own tail from a tmpdir instead.
ENV["RUNES_OBSERVER_JOURNAL"] = "off"
# Same reasoning for signatures: the checkout may carry a real trust store,
# and a test that silently trusts keys it never created is not a test.
ENV["RUNES_OBSERVER_TRUST_DIR"] = File.join(Dir.tmpdir, "runes-observer-untrusted")
# Same reasoning for the declared-fleet panel: without this, every topology
# test renders the developer's real fleet file (the sibling checkout's
# example), so counts and pills depend on whatever the last local edit left
# in it. FleetDeclarationTest builds its own file from a tmpdir instead.
ENV["RUNES_OBSERVER_FLEET"] = "off"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # SQLite is a single-writer store and the observer's own tests assert on
    # the singleton ingest row, so one worker keeps this deterministic.
    parallelize(workers: 1)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    setup do
      # The recorder memoizes "who executed this request" and the ingest
      # heartbeat between calls (it is built for a long-lived process), so
      # tests must clear that state or ordering could leak between them.
      PacketRecorder.reset_cache!
      IngestStatus.delete_all
    end
  end
end
