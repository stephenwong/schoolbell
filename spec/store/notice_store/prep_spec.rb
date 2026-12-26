# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "what to bring or wear" do
  include_context "with a notice store"

  let(:day) { (Date.today + 10).iso8601 }
  let(:fp) { "fp-prep" }

  def seed(fingerprint = fp, **overrides)
    seed_immutable_notice(fingerprint, title: "Craft Day", start_date: day, **overrides)
  end

  def prep(fingerprint = fp) = notices.get(fingerprint).values_at(:prep_notes, :prep_idea, :prep_idea_used)

  it "lets a later newsletter replace the note on an added event, and not an older one" do
    seed(prep_notes: "Wear Christmas clothes", issued_on: "2026-11-09")
    approve_notice(fp, cal_event_id: "c1")
    seed(prep_notes: "Something to change into", issued_on: "2026-12-07")
    seed(prep_notes: "Wear Christmas clothes", issued_on: "2026-11-09")

    expect(notices.get(fp)).to include(prep_notes: "Something to change into", details_updated: true)
  end

  it "only fills a blank idea on a rescan, without marking anything" do
    seed
    approve_notice(fp, cal_event_id: "c1")
    seed(prep_idea: "Apron", needs_review: false)
    seed(prep_idea: "Old shirt")

    expect(notices.get(fp)).to include(prep_idea: "Apron", prep_idea_used: false, details_updated: false)
  end

  it "uses an idea, and keeps it through a rescan until the newsletter states something" do
    seed(prep_idea: "Apron")
    notices.use_prep_idea(fp)
    seed(prep_idea: "Old shirt")
    expect(prep).to eq([nil, "Apron", true])

    seed(prep_notes: "Wear an apron")
    expect(notices.get(fp)[:prep_notes]).to eq("Wear an apron")
  end

  it "refuses to use an idea that is missing or beaten by a note" do
    seed
    seed("noted", prep_notes: "Wear red", prep_idea: "Apron")

    [fp, "noted"].each do |id|
      expect { notices.use_prep_idea(id) }.to raise_error(ArgumentError)
    end
  end

  it "keeps a parent's words, and lets the newsletter in again after a cleared note and Use this" do
    seed(prep_notes: "Wear red", prep_idea: "Apron")
    notices.update_fields(fp, prep_notes: "Wear blue")
    seed(prep_notes: "Wear green")
    expect(notices.get(fp)[:prep_notes]).to eq("Wear blue")

    notices.update_fields(fp, prep_notes: nil)
    notices.use_prep_idea(fp)
    seed(prep_notes: "Wear green")
    expect(notices.get(fp)[:prep_notes]).to eq("Wear green")
  end

  it "treats an untouched box as unchanged, and a cleared one as undoing Use this" do
    seed(prep_idea: "Apron")
    notices.use_prep_idea(fp)
    notices.update_fields(fp, prep_notes: "Apron", title: "Craft")
    expect(prep).to eq([nil, "Apron", true])

    notices.update_fields(fp, prep_notes: nil)
    expect(prep).to eq([nil, "Apron", false])
  end

  it "marks an event that changed while the calendar was being saved" do
    seed(prep_idea: "Apron")
    sent = notices.get(fp)
    notices.use_prep_idea(fp)
    saved = notices.update_sync(fp, status: "approved", cal_event_id: "c1", sent: sent)

    expect(saved[:details_updated]).to be(true)
  end

  describe "merging" do
    it "brings across a used idea, and marks an added event whose calendar line changes" do
      seed("kept", prep_idea: "Old shirt")
      approve_notice("kept", cal_event_id: "c1")
      seed("other", prep_idea: "Apron")
      notices.use_prep_idea("other")

      notices.merge_into("other", "kept")

      expect(prep("kept")).to eq([nil, "Apron", true])
      expect(notices.get("kept")[:details_updated]).to be(true)
    end

    it "lets the newsletter in again when a used idea lands on a cleared note" do
      seed("kept", prep_notes: "Wear red")
      notices.update_fields("kept", prep_notes: nil)
      seed("other", prep_idea: "Apron")
      notices.use_prep_idea("other")

      notices.merge_into("other", "kept")
      seed("kept", prep_notes: "Wear green")

      expect(notices.get("kept")[:prep_notes]).to eq("Wear green")
    end

    it "fills a blank idea without marking anything" do
      seed("kept")
      approve_notice("kept", cal_event_id: "c1")
      seed("other", prep_idea: "Apron")

      notices.merge_into("other", "kept")

      expect(prep("kept")).to eq([nil, "Apron", false])
      expect(notices.get("kept")[:details_updated]).to be(false)
    end

    it "takes the note a parent picks, which undoes a used idea" do
      seed("kept", prep_idea: "Apron")
      notices.use_prep_idea("kept")
      seed("other", prep_notes: "Wear red")

      notices.merge_batch(["other"], "kept", field_overrides: { prep_notes: "Wear red" })

      expect(prep("kept")).to eq(["Wear red", "Apron", false])
    end
  end
end
