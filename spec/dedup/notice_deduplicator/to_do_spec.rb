# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_deduplicator_context"
require_relative "../../../lib/store/firestore_repo"
require_relative "../../../lib/dedup/notice_deduplicator"

RSpec.describe SchoolBell::Dedup::NoticeDeduplicator, "with to-dos" do
  include_context "notice deduplicator"

  def seed(char, **fields)
    repo.upsert_notice(fp(char), { title: "Swimming Carnival", start_date: "2030-05-01", status: "pending" }
                                   .merge(fields))
  end

  def sweep = build_deduper(decisions_client: nil, enabled: false).run

  def reminder(char)
    repo.keep_notice_reminder_link(fp(char), event_id: "r1", date: "2030-05-01", text: "x")
  end

  it "keeps the event that has a reminder, and merges the other into it" do
    seed("a", location: "Pool", action_required: true)
    seed("b")
    reminder("b")
    sweep
    expect(repo.list_notices.map { |n| n[:fingerprint] }).to eq([fp("b")])
  end

  it "asks a parent about an event with a reminder that repeats an added one" do
    seed("a", status: "approved")
    seed("b", action_required: true)
    reminder("b")
    expect(sweep).to eq(expected_counts(flagged: 1))
    expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
  end

  it "asks a parent when a merge would finish a to-do that has a reminder" do
    seed("a", action_required: true)
    seed("b", action_required: true)
    repo.set_notice_to_do_done(fp("a"), Time.now.utc)
    reminder("b")
    expect(sweep).to eq(expected_counts(flagged: 1))
  end

  it "asks a parent when the kept event was unticked and the other has wording" do
    seed("a", location: "Pool", action_required: true)
    seed("b")
    repo.update_notice_fields(fp("a"), action_required: false)
    repo.update_notice_fields(fp("b"), own_action: "Bring a hat")
    expect(sweep[:merged]).to eq(0)
    expect(repo.list_notices.size).to eq(2)
  end
end
