# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "no-school days" do
  include_context "with a notice store"

  let(:day) { (Date.today + 10).iso8601 }
  let(:fp) { "fp-no-school" }

  def seed(fingerprint = fp, title: "Pupil Free Day", **overrides)
    seed_immutable_notice(fingerprint, title: title, start_date: day, **overrides)
  end

  def answer(fingerprint = fp) = notices.get(fingerprint)[:no_school]

  def add(fingerprint = fp) = approve_notice(fingerprint, cal_event_id: "cal-#{fingerprint}")

  it "answers yes when Google takes an event whose title says no school", :aggregate_failures do
    seed
    seed("mufti", title: "Mufti day")
    seed("no")
    seed("gone")
    expect(answer).to be_nil
    notices.update_fields("no", no_school: false)
    %W[#{fp} mufti no].each { |id| add(id) }
    notices.update_sync("gone", sync_status: "detached")

    expect([fp, "mufti", "no", "gone"].map { |id| answer(id) }).to eq([true, nil, false, nil])
  end

  it "keeps the answer after a rename, a rescan, an update and a skip", :aggregate_failures do
    seed
    add
    notices.update_fields(fp, title: "Staff learning day")
    seed(location: "Hall")
    expect(notices.get(fp)).to include(no_school: true, title: "Staff learning day", location: "Hall")

    notices.update_fields(fp, title: "Pupil Free Day", no_school: false)
    seed
    add
    notices.update_sync(fp, status: "skipped")
    expect(answer).to be(false)
  end

  it "doesn't say the calendar is out of date when the box is ticked while Google answers" do
    seed(title: "Mufti day")
    sent = notices.get(fp)
    notices.update_fields(fp, no_school: true)
    notices.update_sync(fp, status: "approved", cal_event_id: "c1", sync_status: "synced", sent: sent)

    expect(notices.get(fp)).to include(no_school: true, details_updated: false)
  end

  it "isn't skipped by the clean-up once it is ticked" do
    [fp, "plain"].each { |id| seed(id) }
    notices.update_fields(fp, no_school: true)

    expect([fp, "plain"].map { |id| notices.skip_if_pending_unlinked(id)&.fetch(:status) }).to eq([nil, "skipped"])
  end

  it "passes an answer to the event that is kept, unless that one has its own" do
    merged = {
      "yes" => [true, nil], "no" => [false, nil], "kept no" => [true, false], "kept yes" => [false, true],
      "neither" => [nil, nil], "skipped yes" => [true, nil, "skipped"]
    }.to_h do |name, (source, kept, status)|
      seed("source #{name}", no_school: source, status: status || "pending")
      seed("kept #{name}", no_school: kept)
      [name, notices.merge_into("source #{name}", "kept #{name}")[:no_school]]
    end

    expect(merged).to eq("yes" => true, "no" => false, "kept no" => false, "kept yes" => true, "neither" => nil,
                         "skipped yes" => nil)
  end
end
