# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

# Guards the rule in AGENTS.md: a page never shows, counts or changes what the
# family's words hide (BL-043). Add new pages and buttons to the lists below.
RSpec.describe "Hidden words, compared with items that never existed" do
  include Rack::Test::Methods
  include FakeDepsHelper

  attr_reader :deps, :mocks

  let(:sha) { "c" * 64 }
  let(:other_sha) { "d" * 64 }
  # A Tuesday in Term 4, so that This week has routines and Monday's events.
  let(:today) { Date.new(2026, 11, 3) }
  let(:monday) { today + 6 }
  let(:pages) { %w[/week /events /events?all=1 /routines /routines?all=1 /routines/out_of_date /newsletters] }
  let(:first) { fingerprint(0) }
  let(:routine) { fingerprint(100) }
  let(:now) { Time.now.utc.floor(6) }
  # In this order: the Getting started card goes once something is added to the
  # calendar, and each Skip remaining needs an event brought back for it to skip.
  # The two buttons for ticked events also get a hidden one, as an old page would send.
  let(:buttons) do
    [["/notices/#{first}/edit", { "title" => "Sports 0", "start_date" => monday.iso8601 }],
     ["/notices/#{first}/skip"], ["/notices/#{first}/restore"],
     ["/routines/#{routine}/edit", { "title" => "Library 0", "days_of_week" => ["TU"], "repeats" => "fortnightly" }],
     ["/routines/#{routine}/week", { "date" => today.iso8601, "shown" => "" }],
     ["/routines/#{routine}/skip"], ["/routines/#{routine}/restore"],
     ["/notices/#{fingerprint(18)}/calendar_remove", { "remove_entry" => "1" }],
     ["/routines/#{fingerprint(106)}/calendar_remove", { "remove_entry" => "1" }],
     ["/notices/#{first}/approve"], ["/routines/#{routine}/sync"], ["/notices/#{first}/use_idea"],
     ["/notices/#{fingerprint(2)}/convert_to_routine"],
     ["/notices/#{fingerprint(1)}/merge", { "target_fingerprint" => first }],
     ["/notices/merge_batch", { "target_fingerprint" => first, "source_fingerprints" => [fingerprint(13)] }],
     ["/notices/#{fingerprint(12)}/restore"], ["/notices/skip_remaining"],
     ["/notices/#{fingerprint(14)}/restore"], ["/notices/skip_remaining?all=1"],
     ["/notices/restore_selected", { "fingerprints" => [12, 14, 1012].map { |n| fingerprint(n) }.join(","),
                                     "skipped_at" => now.iso8601(6) }],
     ["/notices/skip_selected", { "fingerprints" => [0, 12, 14, 1000].map { |n| fingerprint(n) }.join(","),
                                  "removing" => [0, 1000].map { |n| fingerprint(n) }.join(","),
                                  "removing_entries" => [0, 1000].map { |n| fingerprint(n) }.join(",") }],
     ["/notices/clear_skipped"], ["/notices/clear_skipped?all=1"]]
  end

  def app = @app ||= ->(env) { @family_app.call(env) }

  def fingerprint(number) = format("%064x", number + 1)

  def start_family(hidden_words:)
    @deps, @mocks = build_test_deps
    allow(mocks[:oauth]).to receive(:oauth_token_record).and_return(nil)
    @family_app = SchoolBell::App.rack_app(deps)
    clear_cookies
    sign_in_via_callback(mocks[:oauth])
    stub_calendar
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
    deps[:repo].save_hidden_words(hidden_words, [])
    [sha, other_sha].each { |id| deps[:repo].save_newsletter(id, status: "ok", newsletter_title: "News #{id[0]}") }
  end

  def stub_calendar
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive_messages(
      sync_event: { sync_status: "synced", cal_event_id: "cal-1" },
      sync_routine: { sync_status: "synced", cal_event_id: "cal-2" }, remove_entry: nil
    )
  end

  # One of each kind: every status, upcoming and past, and three sets of years.
  def seed_items(event_title, routine_title, from: 0)
    kinds = %w[pending approved skipped].product([monday, monday - 28], [["Year 2"], [], ["Year 5"]])
    kinds.each_with_index do |(status, date, years), i|
      seed_notice(fingerprint(from + i), title: "#{event_title} #{i}", status: status, start_date: date.iso8601,
                                         year_groups: years, newsletter_sha256: sha, needs_review: true,
                                         newsletter_sha256s: [sha, other_sha], action_required: "Pay",
                                         prep_idea: "Towel")
    end
    %w[pending synced skipped].product([["Year 2"], ["Year 5"]]).each_with_index do |(status, years), i|
      seed_routine(fingerprint(from + 100 + i), title: "#{routine_title} #{i}", status: status, year_groups: years,
                                                newsletter_sha256: sha, effective_label: "Term 4",
                                                start_date: "2026-10-12", end_date: "2026-12-18")
    end
  end

  # Its other event is hidden in one family and missing in the other.
  def seed_flagged
    seed_notice(fingerprint(50), title: "Flagged", start_date: monday.iso8601,
                                 possible_duplicate_of: fingerprint(1000), possible_duplicate_title: "Parish Mass 0")
  end

  # Skipped before Skip took the entry out as well.
  def seed_skipped_in_calendar
    linked = { status: "skipped", sync_status: "synced", cal_event_id: "cal-3", year_groups: ["Year 2"] }
    seed_notice(fingerprint(18), title: "Old Fair", start_date: monday.iso8601, **linked)
    seed_routine(fingerprint(106), title: "Old Choir", **linked)
  end

  # Everything the family sees, without form tokens and the count of hidden items.
  def responses
    seen = pages.to_h { |path| [path, (get path) && comparable] }
    csrf = csrf_token_for("/events")
    buttons.each do |(path, params)|
      post_with_csrf(path, params || {}, csrf: csrf, htmx: true)
      seen["POST #{path}"] = comparable
    end
    seen
  end

  def comparable
    body = last_response.body.gsub(%r{<p class="hidden-count">.*?</p>}m, "")
                        .gsub(/(name="_csrf"[^>]*?value|name="csrf-token" content)="[^"]*"/, "")
    [last_response.status, body.gsub(/\s+/, " ").gsub("> <", "><")]
  end

  def hidden_items
    (deps[:repo].list_notices + deps[:repo].list_routines).select { |item| item[:title].include?("Mass") }
  end

  it "gives the same pages and button results, and leaves the hidden items alone" do
    # Undo sends the time of the skip, so both families need the same one.
    allow(Time).to receive(:now).and_return(now)
    allow(Date).to receive(:today).and_return(today)
    start_family(hidden_words: ["Mass"])
    seed_items("Sports", "Library")
    seed_items("Parish Mass", "Choir Mass", from: 1000)
    seed_flagged
    seed_skipped_in_calendar
    before = hidden_items
    expect(before.size).to eq(24)
    filtered = responses
    expect(hidden_items).to eq(before)

    # With no words at all, a merge is offered even when the other event has gone.
    start_family(hidden_words: ["Nothing has this"])
    seed_items("Sports", "Library")
    seed_flagged
    seed_skipped_in_calendar
    without = responses

    expect(filtered.values.map(&:first).uniq).to eq([200])
    expect(filtered["POST /notices/restore_selected"].last).to include("Brought back 2 events. Left 1 event alone")
    expect(filtered["POST /notices/skip_selected"].last).to include("Skipped 3 events. Left 1 event alone")
    expect(filtered["POST /routines/#{fingerprint(106)}/calendar_remove"].last).not_to include("Remove from Calendar")
    expect(filtered["/events"].last).to include("Remove from Calendar", "Flagged", 'data-possible-duplicate="false"')
    expect(filtered["/events"].last).not_to include("Possible duplicate", 'data-possible-duplicate="true"')
    expect(filtered["POST /routines/#{routine}/week"].last).to include("Next: Tue 3 Nov")
    # Without these, two empty pages would match.
    expect(filtered["/week"].last).to include("Sports 0", "Sports 6", "Library 0", "Library 2", "Mark done")
    expect(filtered.reject { |path, seen| seen == without[path] }.keys).to eq([])
  end

  # A new page isn't compared above until it is added. If it reads a whole list
  # itself, this says so. Reads outside lib/routes are not checked.
  it "knows every place in the routes that reads a whole list" do
    root = File.expand_path("../../lib/routes", __dir__)
    reads = Dir["#{root}/**/*.rb"].to_h do |file|
      [file.delete_prefix("#{root}/"), File.read(file).scan(/\blist_(?:notices|routines)\b/).size]
    end

    expect(reads.select { |_file, count| count.positive? }).to eq(
      "admin_events_handlers.rb" => 2, "admin_newsletters_handlers.rb" => 2,
      "admin_routines/out_of_date_handlers.rb" => 1, "admin_routines_handlers.rb" => 2,
      "admin_settings_handlers.rb" => 2, "admin_week_handlers.rb" => 2, "guide_responses.rb" => 2,
      "request_records.rb" => 5, "route_responses.rb" => 1
    ), "A page reads a whole list in a new place. Pass it through visible_notices, visible_routines or " \
       "split_by_words, add the page to this spec, then update these counts. Found: #{reads}"
  end
end
