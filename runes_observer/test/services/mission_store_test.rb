require "test_helper"
require "tmpdir"

class MissionStoreTest < ActiveSupport::TestCase
  setup do
    @tmp = Dir.mktmpdir("runes-workspace")
    FileUtils.mkdir_p(File.join(@tmp, "docs", "epics"))
    FileUtils.mkdir_p(File.join(@tmp, "docs", "missions"))
    @old = ENV["RUNES_OBSERVER_WORKSPACE"]
    ENV["RUNES_OBSERVER_WORKSPACE"] = @tmp
    MissionStore.reset_cache!

    File.write(File.join(@tmp, "docs", "epics", "20261112-090000-abc-launch.md"), "# Launch product Alpha\n\nBody.\n")
    File.write(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.md"), "# Contacter 10 prospects\n\nMission body.\n")
    File.write(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.json"),
               JSON.generate("mission_title" => "Contacter 10 prospects", "source" => "epic:launch",
                             "source_path" => "docs/epics/20261112-090000-abc-launch.md",
                             "todos" => ["Appeler Jean", { "title" => "Envoyer email" }]))
    File.write(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.mmd"), <<~MMD)
      %% Code: M-001
      %% Mission: Contacter 10 prospects
      kanban
        Todo:
          - [ ] Appeler Jean (Assigné: Jean)
        In Progress:
        Done:
          - [x] Identifier les prospects
        Blocked:
    MMD
  end

  teardown do
    ENV["RUNES_OBSERVER_WORKSPACE"] = @old
    MissionStore.reset_cache!
    FileUtils.remove_entry(@tmp)
  end

  test "root comes from RUNES_OBSERVER_WORKSPACE" do
    assert_equal @tmp, MissionStore.root
  end

  test "epics are listed newest first with their heading as title" do
    epics = MissionStore.epics
    assert_equal 1, epics.size
    assert_equal "Launch product Alpha", epics.first.title
    assert_match(/launch\z/, epics.first.id)
  end

  test "missions read the sidecar title and todos" do
    missions = MissionStore.missions
    assert_equal 1, missions.size
    m = missions.first
    assert_equal "Contacter 10 prospects", m.title
    assert_equal "epic:launch", m.source
    assert_equal 2, m.todos.size
  end

  test "find_mission is containment-checked" do
    assert_nil MissionStore.find_mission("../epics/20261112-090000-abc-launch")
    assert_nil MissionStore.find_mission("nope")
    assert_not_nil MissionStore.find_mission("20261112-100000-def-contact")
  end

  test "board_for parses the .mmd through Runes::Kanban when present" do
    m = MissionStore.find_mission("20261112-100000-def-contact")
    board = MissionStore.board_for(m)

    assert_equal :file, board[:source]
    assert_equal 1, board[:columns]["todo"].size
    assert_equal "Appeler Jean", board[:columns]["todo"].first[:title]
    assert_equal "Jean", board[:columns]["todo"].first[:assignee]
    assert_equal 1, board[:columns]["done"].size
    assert board[:columns]["done"].first[:done]
    assert_equal "M-001", board[:header]["code"]
  end

  test "board_for derives from sidecar todos when there is no .mmd" do
    File.delete(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.mmd"))
    m = MissionStore.find_mission("20261112-100000-def-contact")
    board = MissionStore.board_for(m)

    assert_equal :derived, board[:source]
    assert_equal 2, board[:columns]["todo"].size
    assert_equal "Envoyer email", board[:columns]["todo"].last[:title]
  end

  test "empty workspace lists nothing" do
    ENV["RUNES_OBSERVER_WORKSPACE"] = Dir.mktmpdir("empty-ws")
    MissionStore.reset_cache!
    assert_equal [], MissionStore.epics
    assert_equal [], MissionStore.missions
  end

  # --- slice 3 write paths -------------------------------------------------

  test "write_epic sanitizes, numbers and writes atomically" do
    path = MissionStore.write_epic("Launch the thing\n\nbody without heading")
    assert_match(%r{docs/epics/E-1-launch-the-thing\.md\z}, path)
    content = File.read(path)
    assert content.start_with?("# "), "a heading is guaranteed"
    assert_match "Launch the thing", content

    path2 = MissionStore.write_epic("# Second\n")
    assert_match(/E-2-second\.md\z/, path2)
  end

  test "write_epic refuses empty and oversize bodies" do
    assert_raises(MissionStore::Error) { MissionStore.write_epic("   ") }
    assert_raises(MissionStore::Error) { MissionStore.write_epic("x" * (MissionStore::MAX_EPIC_BYTES + 1)) }
  end

  test "epic_path is containment-checked" do
    path = MissionStore.write_epic("# T\n")
    id = File.basename(path, ".md")
    assert_equal path, MissionStore.epic_path(id)
    assert_nil MissionStore.epic_path("../missions/x")
    assert_nil MissionStore.epic_path("nope")
  end

  test "move_card moves a card through Runes::Kanban and round-trips" do
    m = MissionStore.find_mission("20261112-100000-def-contact")
    result = MissionStore.move_card(m, index: 0, to: "done")

    assert_equal "todo", result[:from]
    assert_equal "done", result[:to]
    assert_equal "Appeler Jean", result[:title]

    reparsed = Runes::Kanban.parse(File.read(result[:path]))
    assert_equal 0, reparsed[:columns]["todo"].size
    assert_equal 2, reparsed[:columns]["done"].size
    assert reparsed[:columns]["done"].last.done
    assert_equal [], Runes::Kanban.validate(File.read(result[:path]))
  end

  test "move_card refuses unknown columns and bad indexes" do
    m = MissionStore.find_mission("20261112-100000-def-contact")
    assert_match(/unknown column/, MissionStore.move_card(m, index: 0, to: "sideways")[:error])
    assert_match(/no card at index/, MissionStore.move_card(m, index: 99, to: "done")[:error])
    assert_match(/already/, MissionStore.move_card(m, index: 0, to: "todo")[:error])
  end

  test "board_for falls back to derived todos on a malformed .mmd" do
    File.write(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.mmd"),
               "not a kanban\n  - [ ] broken line\n")
    m = MissionStore.find_mission("20261112-100000-def-contact")
    board = MissionStore.board_for(m)

    assert_equal :derived, board[:source]
    assert_equal "Appeler Jean", board[:columns]["todo"].first[:title]
  end

  test "move_card rejects malformed boards and negative indexes without writing" do
    mmd = File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.mmd")
    File.write(mmd, "not a kanban\n  - [ ] broken line\n")
    m = MissionStore.find_mission("20261112-100000-def-contact")
    before = File.read(mmd)

    assert_match(/malformed board/, MissionStore.move_card(m, index: 0, to: "done")[:error])
    assert_equal before, File.read(mmd)

    assert_match(/invalid card index/, MissionStore.move_card(m, index: -1, to: "done")[:error])
    assert_match(/invalid card index/, MissionStore.move_card(m, index: "0", to: "done")[:error])
  end

  test "write_epic only treats markdown headings with a space as headings" do
    path = MissionStore.write_epic("#hashtag title\n\nbody")
    assert File.read(path).start_with?("# #hashtag title"), "non-heading gets a real heading"
    assert_match(/hashtag-title/, File.basename(path))
  end

  test "move_card creates the .mmd from sidecar todos when none exists" do
    File.delete(File.join(@tmp, "docs", "missions", "20261112-100000-def-contact.mmd"))
    m = MissionStore.find_mission("20261112-100000-def-contact")

    result = MissionStore.move_card(m, index: 0, to: "in_progress")

    assert_equal "todo", result[:from]
    assert File.file?(result[:path])
    reparsed = Runes::Kanban.parse(File.read(result[:path]))
    assert_equal 1, reparsed[:columns]["in_progress"].size
    assert_equal "Appeler Jean", reparsed[:columns]["in_progress"].first.title
  end

  test "append_journal writes one JSONL line with a timestamp" do
    journal = File.join(@tmp, "journal.jsonl")
    old = ENV["RUNES_OBSERVER_JOURNAL"]
    ENV["RUNES_OBSERVER_JOURNAL"] = journal

    assert MissionStore.append_journal("event" => "board_card_moved", "mission" => "m1")

    lines = File.readlines(journal)
    assert_equal 1, lines.size
    entry = JSON.parse(lines.first)
    assert_equal "board_card_moved", entry["event"]
    assert entry["at"].present?
  ensure
    ENV["RUNES_OBSERVER_JOURNAL"] = old
  end

  test "append_journal serializes concurrent writers and rotates a large log" do
    journal = File.join(@tmp, "log", "journal.jsonl")
    old = ENV["RUNES_OBSERVER_JOURNAL"]
    ENV["RUNES_OBSERVER_JOURNAL"] = journal
    FileUtils.mkdir_p(File.dirname(journal))
    File.open(journal, "w") { |f| f.truncate(MissionStore::JOURNAL_ROTATE_BYTES + 1) }

    threads = 12.times.map do |i|
      Thread.new { MissionStore.append_journal("event" => "e#{i}") }
    end
    threads.each(&:join)

    lines = File.readlines(journal)
    assert_equal 12, lines.size
    assert_equal (0...12).map { |i| "e#{i}" }.sort, lines.map { |l| JSON.parse(l)["event"] }.sort
    assert_operator Dir.glob("#{journal}.*").size, :>=, 1, "the oversized journal was rotated"
  ensure
    ENV["RUNES_OBSERVER_JOURNAL"] = old
  end

  test "append_journal is a no-op when off" do
    old = ENV["RUNES_OBSERVER_JOURNAL"]
    ENV["RUNES_OBSERVER_JOURNAL"] = "off"
    assert_not MissionStore.append_journal("event" => "x")
  ensure
    ENV["RUNES_OBSERVER_JOURNAL"] = old
  end
end
