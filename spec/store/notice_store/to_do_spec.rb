# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "to-dos and reminders" do
  include_context "with a notice store"

  let(:day) { (Date.today + 10).iso8601 }
  let(:later) { (Date.today + 17).iso8601 }
  let(:fp) { "fp-to-do" }
  let(:reminder) { { event_id: "r1", date: day, text: "Forms\nPay" } }

  def seed(fingerprint = fp, **overrides)
    seed_immutable_notice(fingerprint, title: "Forms", start_date: day, action_required: "Return form", **overrides)
  end

  def linked(fingerprint = fp)
    notices.get(fingerprint).slice(:reminder_event_id, :reminder_date, :reminder_text)
  end

  it "reads the five fields as blank on an event saved without them" do
    seed
    expect(notices.get(fp).values_at(:to_do_done_at, :own_action, :reminder_event_id, :reminder_date, :reminder_text))
      .to eq([nil] * 5)
  end

  it "keeps all five when a newsletter brings new wording and a new due date" do
    seed
    notices.update_fields(fp, own_action: "Pay $5")
    notices.save_reminder(fp, **reminder)
    notices.set_to_do_done(fp, Time.now.utc)
    before = notices.get(fp)

    seed(action_required: "Return the new form", deadline: (Date.today + 5).iso8601)

    kept = %i[to_do_done_at own_action reminder_event_id reminder_date reminder_text]
    expect(notices.get(fp).slice(*kept)).to eq(before.slice(*kept))
    expect(notices.get(fp)[:edited_fields]).to include("own_action")
  end

  it "ticks and unticks" do
    seed
    expect(notices.set_to_do_done(fp, Time.now.utc)[:to_do_done_at]).not_to be_nil
    expect(notices.set_to_do_done(fp, nil)[:to_do_done_at]).to be_nil
  end

  it "saves a reminder only while the to-do is still open" do
    seed
    expect(notices.save_reminder(fp, **reminder)).to include(reminder_event_id: "r1")
    seed("done")
    notices.set_to_do_done("done", Time.now.utc)
    expect(notices.save_reminder("done", **reminder)).to be_nil
    expect(notices.save_reminder("gone", **reminder)).to be_nil
  end

  it "clears a reminder if nothing changed since it was read, or the to-do is closed by now" do
    seed
    read = notices.save_reminder(fp, **reminder)
    notices.save_reminder(fp, **reminder)
    notices.clear_reminder(fp, event_id: "r1", updated_at: read[:updated_at])
    expect(linked).to include(reminder_event_id: "r1")

    notices.clear_reminder(fp, event_id: "r1", updated_at: notices.get(fp)[:updated_at])
    expect(linked.values).to eq([nil] * 3)

    { "ticked" => -> { notices.set_to_do_done("ticked", Time.now.utc) },
      "skipped" => -> { notices.update_sync("skipped", status: "skipped") } }.each do |name, close|
      seed(name)
      read = notices.save_reminder(name, **reminder)
      close.call
      notices.clear_reminder(name, event_id: "r2", updated_at: read[:updated_at])
      expect(linked(name)).to include(reminder_event_id: "r1")
      notices.clear_reminder(name, event_id: "r1", updated_at: read[:updated_at])
      expect(linked(name).values).to eq([nil] * 3)
    end
  end

  it "keeps the link of a reminder it couldn't remove, on the event or the one it was merged into" do
    seed
    seed("kept", title: "Kept")
    notices.set_to_do_done(fp, Time.now.utc)
    expect(notices.keep_reminder_link(fp, **reminder)).to be(true)
    expect(linked).to include(reminder_event_id: "r1")

    seed("source", title: "Source")
    notices.merge_into("source", "kept")
    expect(notices.keep_reminder_link("source", **reminder)).to be(true)
    expect(linked("kept")).to include(reminder_event_id: "r1")
    expect(notices.keep_reminder_link("source", **reminder, event_id: "r2")).to be(false)
  end

  describe "an event with a reminder" do
    let(:refusal) { SchoolBell::Store::ReminderError }

    before do
      seed
      seed("other", title: "Other")
      notices.save_reminder(fp, **reminder)
    end

    it "can't be deleted or merged away" do
      notices.update_sync(fp, status: "skipped")
      expect { notices.delete(fp) }.to raise_error(refusal, /reminder/)
      expect(notices.delete_skipped).to eq(0)
      expect { notices.merge_into(fp, "other") }.to raise_error(refusal, /reminder/)
      expect(notices.get(fp)).to include(status: "skipped")
    end

    it "is passed over by a clean-up's skip and by Skip remaining" do
      expect(notices.skip_if_pending_unlinked(fp)).to be_nil
      expect(notices.bulk_update_sync([fp, "other"], status: "skipped", expected_status: "pending").size).to eq(2)
      expect([fp, "other"].map { |id| notices.get(id)[:status] }).to eq(%w[pending skipped])
    end
  end

  describe "merging" do
    before do
      seed("kept", title: "Kept")
      seed("source", title: "Source")
    end

    it "leaves the to-do done if either event was done" do
      notices.set_to_do_done("source", Time.now.utc)
      expect(notices.merge_into("source", "kept")[:to_do_done_at]).not_to be_nil
    end

    it "stays done when a newsletter repeats the event that was merged away" do
      notices.set_to_do_done("source", Time.now.utc)
      notices.merge_into("source", "kept")
      seed("source", title: "Source", action_required: "Return it soon")
      expect(notices.get("kept")[:to_do_done_at]).not_to be_nil
      expect(notices.get("source")[:status]).to eq("merged")
    end

    it "refuses to finish a to-do whose reminder is still in Google Calendar" do
      notices.set_to_do_done("source", Time.now.utc)
      notices.save_reminder("kept", **reminder)
      expect { notices.merge_into("source", "kept") }
        .to raise_error(SchoolBell::Store::ReminderError, /reminder/)
      expect(notices.get("source")).to include(status: "pending")
      expect(notices.get("kept")).to include(to_do_done_at: nil)
    end

    it "gives a kept event with no wording the other's, unless a parent unticked it" do
      notices.update_fields("source", own_action: "Pay $5")
      expect(notices.merge_into("source", "kept")[:own_action]).to eq("Pay $5")

      seed("unticked", title: "Unticked")
      seed("typed", title: "Typed")
      notices.update_fields("unticked", action_required: false)
      notices.update_fields("typed", own_action: "Pay $5")
      expect(notices.merge_into("typed", "unticked")[:own_action]).to be_nil
    end
  end

  describe "a standalone item ticked, then moved a week by a newsletter" do
    before do
      seed
      notices.set_to_do_done(fp, Time.now.utc)
      seed("moved", start_date: later)
    end

    it "comes back as a new open to-do, and merging them leaves it done" do
      expect(notices.get(fp)[:to_do_done_at]).not_to be_nil
      expect(notices.get("moved")[:to_do_done_at]).to be_nil
      expect(notices.merge_into("moved", fp)[:to_do_done_at]).not_to be_nil
    end
  end
end
