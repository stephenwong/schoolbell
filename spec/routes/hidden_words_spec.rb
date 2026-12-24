# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "Hidden words on every page (BL-043)" do
  include_context "rack app with fake deps"

  let(:sha) { "c" * 64 }
  let(:sports) { "1" * 64 }
  let(:mass) { "2" * 64 }
  let(:soon) { SchoolBell::TermCalendar.monday_of(Date.today + 7).iso8601 }
  def body = last_response.body

  before do
    sign_in_via_callback(mocks[:oauth])
    deps[:repo].save_hidden_words(["Mass"], [])
    deps[:repo].save_newsletter(sha, source_url: "https://school.example.edu.au/enews?nid=1", status: "ok",
                                     newsletter_title: "Weekly News")
  end

  def event(fingerprint, title, **)
    seed_notice(fingerprint, title: title, start_date: soon, newsletter_sha256: sha, **)
  end

  def routine(fingerprint, title, **) = seed_routine(fingerprint, title: title, newsletter_sha256: sha, **)

  def visit(path)
    get path
    expect(last_response.status).to eq(200)
    last_response.body
  end

  def htmx_post(path, params = {}) = post_with_csrf(path, params, csrf: csrf, htmx: true)

  def status_of(fingerprint) = deps[:repo].get_notice(fingerprint)&.fetch(:status)

  it "leaves hidden events and routines off every page and count" do
    event(sports, "Sports Day")
    event(mass, "Parish Mass", action_required: "Return the form")
    routine("a" * 64, "Library Day")
    routine("b" * 64, "Choir Mass")

    expect(visit("/events")).to include("Sports Day", "1 hidden by your filters", 'href="/settings#hidden-now"')
    expect(body).not_to include("Parish Mass")
    expect(body[%r{<section id="getting-started".*?</section>}m]).to include("1 event and 1 routine to check")
    expect(visit("/routines")).to include("Library Day", "1 hidden by your filters")
    expect(body).not_to include("Choir Mass")
    expect(visit("/newsletters")).to include("1 event", "1 routine")
    expect(body).not_to include("Parish Mass", "Choir Mass")
    expect(visit("/settings")).to include("Parish Mass", "Choir Mass", "Hidden by “Mass”")
  end

  it "shows everything as before with no hidden words" do
    deps[:repo].save_hidden_words([], [])
    event(mass, "Parish Mass")

    expect(visit("/events")).to include("Parish Mass")
    expect(body).not_to include("hidden by your filters")
    expect(visit("/settings")).not_to include('id="hidden-now"')
  end

  it "leaves hidden events alone when skipping or clearing the rest" do
    event(sports, "Sports Day")
    event(mass, "Parish Mass")

    htmx_post("/notices/skip_remaining")
    expect([status_of(sports), status_of(mass)]).to eq(%w[skipped pending])
    expect(body).not_to include("Parish Mass")

    deps[:repo].update_notice_sync(mass, status: "skipped")
    htmx_post("/notices/clear_skipped")
    expect([status_of(sports), status_of(mass)]).to eq([nil, "skipped"])
    expect(body).not_to include("Parish Mass")
  end

  it "keeps hidden events off the list redrawn after a merge" do
    event(sports, "Sports Day")
    event("3" * 64, "Athletics Day")
    event(mass, "Parish Mass")

    htmx_post("/notices/merge_batch", "target_fingerprint" => sports, "source_fingerprints" => ["3" * 64])

    expect(body).to include("Merged 1 event into Sports Day.")
    expect(body).not_to include("Parish Mass")
  end

  it "says so beside the last Getting started step when nothing hidden is counted" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
    event(mass, "Parish Mass", year_groups: ["Year 5"], status: "skipped")

    expect(visit("/events")).to include("Step 3 of 3", "Nothing to show here. Some are hidden by your filters.")
  end

  describe "a page with everything hidden" do
    let(:filtered) { "Nothing to show here. Some are hidden by your filters." }

    before { deps[:repo].finish_guide("sub-parent-1") }

    it "says so for events, even when none of them are counted" do
      event(mass, "Parish Mass", start_date: "2020-03-01")

      expect(visit("/events")).to include(filtered)
      expect(body).not_to include("No events to review yet", "hidden by your filters</a>")
      expect(visit("/settings")).to include("Only past events or other year groups are hidden right now")

      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
      deps[:repo].update_notice_sync(mass, status: "skipped")
      deps[:repo].delete_notice(mass)
      event(mass, "Parish Mass", year_groups: ["Year 5"])

      expect(visit("/events")).to include(filtered)
    end

    it "says so for routines in another year group, whichever years are shown" do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
      routine("b" * 64, "Choir Mass", year_groups: ["Year 5"])

      %w[/routines /routines?all=1].each do |path|
        expect(visit(path)).to include(filtered)
        expect(body).not_to include("No routines yet", "1 hidden")
      end
    end
  end

  describe "a newsletter with nothing left to show" do
    def found = visit("/newsletters")[%r{<div class="nl-found">.*?</div>}m]

    it "counts what is hidden, and doesn't say nothing was found" do
      event(mass, "Parish Mass")

      expect(found).to include("1 hidden by your filters")
      expect(found).not_to include("Nothing found")
    end

    it "gives no number for past events, other year groups or ones it only mentions" do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
      {
        "past" => { start_date: "2020-03-01" },
        "other year group" => { year_groups: ["Year 5"] },
        "only mentioned" => { newsletter_sha256: "d" * 64, newsletter_sha256s: [sha] }
      }.each do |kind, attrs|
        event(mass, "Parish Mass", **attrs)
        expect([kind, found]).to match([kind, include("Hidden by your filters")])
        deps[:repo].update_notice_sync(mass, status: "skipped")
        deps[:repo].delete_notice(mass)
      end
    end

    it "keeps No new items when it also mentions a visible event" do
      event(mass, "Parish Mass")
      event(sports, "Sports Day", newsletter_sha256: "d" * 64, newsletter_sha256s: [sha])

      expect(found).to include("No new items")
    end
  end

  describe "the offer to merge into another event" do
    def offered? = body.include?("Possible duplicate of")

    def seed_pair(other_title, **)
      event(mass, other_title, **)
      event(sports, "Sports Day", possible_duplicate_of: mass, possible_duplicate_title: other_title)
    end

    def offers
      list = visit("/events") && offered?
      htmx_post("/notices/#{sports}/edit", "title" => "Sports Day", "start_date" => soon)
      [list, offered?]
    end

    it "is made only while the other event is visible, in the list and on a redrawn card" do
      seed_pair("Swimming")
      expect(offers).to eq([true, true])

      deps[:repo].save_hidden_words(["swimming"], [])
      expect(offers).to eq([false, false])
    end

    it "is not made for an event merged into a hidden one" do
      seed_pair("Swimming")
      event("3" * 64, "Parish Mass", location: "Hall")
      deps[:repo].merge_notice_into(mass, "3" * 64)
      event(sports, "Sports Day", possible_duplicate_of: mass, possible_duplicate_title: "Swimming")
      deps[:repo].flag_notice_possible_duplicate_if_pending_unlinked(sports, target_fingerprint: mass,
                                                                             target_title: "Swimming")

      expect(offers).to eq([false, false])
    end

    it "is left off a redrawn card when the other event can't be read" do
      seed_pair("Swimming")
      allow(deps[:repo]).to receive(:get_notice).and_call_original
      allow(deps[:repo]).to receive(:get_notice).with(mass).and_raise(IOError, "boom")

      expect(offers).to eq([true, false])
      expect(last_response.status).to eq(200)
    end

    it "is still made with no hidden words" do
      deps[:repo].save_hidden_words([], [])
      seed_pair("Swimming")

      expect(offers).to eq([true, true])
    end
  end
end
