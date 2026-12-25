# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/to_dos"

RSpec.describe SchoolBell::ToDos do
  today = Date.new(2026, 3, 20)
  iso = ->(offset) { (today + offset).iso8601 }

  def state(today, **record)
    described_class.state({ status: "pending" }.merge(record), today: today)
  end

  it "knows which events are to-dos, and how each stands" do
    rows = {
      "action needed" => { action_required: true, start_date: iso.call(3) },
      "text action" => { action_required: "Return the form", start_date: iso.call(3) },
      "due date only" => { deadline: iso.call(3), start_date: iso.call(9) },
      "neither" => { start_date: iso.call(3), action_required: false },
      "due today" => { action_required: true, start_date: iso.call(0) },
      "1 day late" => { action_required: true, start_date: iso.call(-1) },
      "14 days late" => { action_required: true, start_date: iso.call(-14) },
      "15 days late" => { action_required: true, start_date: iso.call(-15) },
      "due date beats start" => { deadline: iso.call(-1), start_date: iso.call(9) },
      "undated" => { action_required: true, start_date: "" },
      "skipped" => { action_required: true, start_date: iso.call(3), status: "skipped" },
      "merged" => { action_required: true, start_date: iso.call(3), status: "merged" },
      "done" => { action_required: true, start_date: iso.call(-1), to_do_done_at: "2026-03-18" },
      "added" => { action_required: true, start_date: iso.call(3), status: "approved" }
    }

    expect(rows.transform_values { |record| state(today, **record) }).to eq(
      "action needed" => :open, "text action" => :open, "due date only" => :open, "neither" => :none,
      "due today" => :open, "1 day late" => :overdue, "14 days late" => :overdue, "15 days late" => :none,
      "due date beats start" => :overdue, "undated" => :open, "skipped" => :none, "merged" => :none,
      "done" => :done, "added" => :open
    )
  end

  it "takes the due date from the deadline, or else the start date" do
    rows = [{ deadline: "2026-03-22", start_date: "2026-03-30" }, { start_date: "2026-03-30" }, { start_date: "" }]
    expect(rows.map { |record| described_class.due_date(record) })
      .to eq([Date.new(2026, 3, 22), Date.new(2026, 3, 30), nil])
  end

  it "prefers the parent's wording to the newsletter's" do
    rows = [{ own_action: "Pay $5", action_required: "Return form" }, { action_required: "Return form" },
            { action_required: true }]
    expect(rows.map { |record| described_class.wording(record) }).to eq(["Pay $5", "Return form", nil])
  end

  describe "which reminder button to offer" do
    let(:base) { { title: "Forms", action_required: true, start_date: "2026-03-25", status: "pending" } }
    let(:saved) do
      base.merge(reminder_event_id: "r1", reminder_date: "2026-03-25",
                 reminder_text: described_class.reminder_text(base))
    end

    def offered(record, now = Time.new(2026, 3, 20, 12))
      described_class.reminder(record, now: now)
    end

    it "follows the rules for add, update and remove" do
      rows = {
        "open" => offered(base),
        "just before 9pm the night before" => offered(base, Time.new(2026, 3, 24, 20, 59)),
        "after 9pm the night before" => offered(base, Time.new(2026, 3, 24, 21)),
        "undated" => offered(base.merge(start_date: "")),
        "done" => offered(base.merge(to_do_done_at: "x")),
        "saved" => offered(saved),
        "new date" => offered(saved.merge(deadline: "2026-03-24")),
        "new title" => offered(saved.merge(title: "Forms again")),
        "new wording" => offered(saved.merge(own_action: "Pay")),
        "saved, then ticked" => offered(saved.merge(to_do_done_at: "x")),
        "saved, then unticked" => offered(saved.merge(action_required: false)),
        "saved, date passed" => offered(saved, Time.new(2026, 3, 26, 9)),
        "saved, date cleared" => offered(saved.merge(start_date: "")),
        "saved, skipped" => offered(saved.merge(status: "skipped"))
      }

      expect(rows).to eq(
        "open" => :add, "just before 9pm the night before" => :add, "after 9pm the night before" => nil,
        "undated" => nil, "done" => nil, "saved" => :set, "new date" => :new_date, "new title" => :new_details,
        "new wording" => :new_details, "saved, then ticked" => :stale, "saved, then unticked" => :stale,
        "saved, date passed" => :stale, "saved, date cleared" => :stale, "saved, skipped" => :stale
      )
    end

    it "says when the alert time has passed" do
      expect([Time.new(2026, 3, 24, 20), Time.new(2026, 3, 24, 22)].map do |now|
        described_class.alert_passed?(base, now: now)
      end).to eq([false, true])
    end
  end
end
