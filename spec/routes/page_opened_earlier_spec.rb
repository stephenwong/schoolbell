# frozen_string_literal: true

require "spec_helper"
require_relative "../support/admin_events_context"

# The other parent, or a newsletter, can change things while a page stays open.
RSpec.describe "Saving from a page that was opened earlier" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 10).iso8601 }

  describe "an event's edit form" do
    let(:form) do
      { "title" => "Parent Interviews", "start_date" => day, "end_date" => "", "start_time" => "09:00",
        "end_time" => "10:00", "location" => "", "year_groups" => "" }
    end

    before do
      seed_notice(fp1, title: "Parent Interviews", start_date: day, start_time: "09:00", end_time: "10:00")
      csrf
      repo.update_notice_fields(fp1, start_time: "13:15", end_time: "14:15", location: "Library")
    end

    def save(changed, **fields)
      post_with_csrf("/notices/#{fp1}/edit", form.merge("changed" => changed, **fields.transform_keys(&:to_s)),
                     csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      repo.get_notice(fp1)
    end

    it "saves only what was changed on it" do
      expect(save("deadline", deadline: day))
        .to include(deadline: day, start_time: "13:15", end_time: "14:15", location: "Library")
      expect(save("")).to include(start_time: "13:15", location: "Library")
    end

    it "saves a start together with its end" do
      expect(save("end_time", end_time: "10:30"))
        .to include(start_time: "09:00", end_time: "10:30", location: "Library")
    end

    it "shows a time typed here when the event has become all day since" do
      repo.update_notice_fields(fp1, all_day: true)
      expect(save("location", location: "Hall")).to include(all_day: true, location: "Hall")
      expect(save("start_time", start_time: "09:30")).to include(all_day: false, start_time: "09:30")
      expect(last_response.body).to include("9:30")
    end

    it "doesn't leave an end time before the start when only the days change" do
      next_day = (Date.today + 11).iso8601
      repo.update_notice_fields(fp1, end_date: next_day, start_time: "18:00", end_time: "09:00")
      expect(save("end_date")).to include(end_date: nil, start_time: "18:00", end_time: nil)
    end

    it "saves the whole form when the page doesn't say what changed" do
      post_with_csrf("/notices/#{fp1}/edit", form, csrf: csrf, htmx: true)
      expect(repo.get_notice(fp1)).to include(start_time: "09:00", end_time: "10:00", location: nil)
    end
  end

  it "saves only what was changed on a routine's edit form" do
    seed_routine(fp1, title: "Library Day", days_of_week: ["WE"], start_date: day)
    form = { "title" => "Library Day", "days_of_week" => ["TU"], "reminder_time" => "07:30" }

    post_with_csrf("/routines/#{fp1}/edit", form.merge("changed" => "reminder_time"), csrf: csrf, htmx: true)

    expect(repo.get_routine(fp1)).to include(reminder_time: "07:30", days_of_week: ["WE"], start_date: day)
  end

  it "saves the evening reminder when only its box or its time was changed, and otherwise leaves it" do
    seed_routine(fp1, title: "Library Day", days_of_week: ["WE"], start_date: day)
    save = lambda do |changed, **fields|
      form = { "title" => "Library Day", "days_of_week" => ["WE"], "evening_time" => "19:30", "changed" => changed }
      post_with_csrf("/routines/#{fp1}/edit", form.merge(fields.transform_keys(&:to_s)), csrf: csrf, htmx: true)
      repo.get_routine(fp1)[:evening_time]
    end

    expect(save.call("no_evening_reminder", no_evening_reminder: "1")).to eq("none")
    expect(save.call("title")).to eq("none")
    expect(save.call("evening_time", evening_time: "20:15")).to eq("20:15")
    expect(save.call("reminder_time")).to eq("20:15")
    expect(save.call("no_evening_reminder")).to eq("19:30")

    # A page from before the evening reminder, whose form doesn't say what changed.
    repo.update_routine_fields(fp1, { evening_time: "none" })
    post_with_csrf("/routines/#{fp1}/edit", { "title" => "Library", "days_of_week" => ["WE"] }, csrf: csrf, htmx: true)
    expect(repo.get_routine(fp1)).to include(title: "Library", evening_time: "none")
  end

  describe "a button for the whole list" do
    before { [fp1, fp2].each { |fingerprint| seed_notice(fingerprint, title: "Cake Stall", start_date: day) } }

    def statuses = [fp1, fp2].map { |fingerprint| repo.get_notice(fingerprint)&.fetch(:status) }

    it "skips only the events that were on it" do
      post_with_csrf("/notices/skip_remaining", { "shown" => fp1 }, csrf: csrf, htmx: true)
      expect(statuses).to eq(%w[skipped pending])
      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect(statuses).to eq(%w[skipped skipped])
    end

    it "deletes only the skipped events that were on it" do
      repo.bulk_update_notice_sync([fp1, fp2], status: "skipped")
      post_with_csrf("/notices/clear_skipped", { "shown" => fp1 }, csrf: csrf, htmx: true)
      expect(last_response.body).to include("Cleared 1 skipped event.")
      expect(statuses).to eq([nil, "skipped"])
    end
  end

  describe "the children in Settings" do
    let(:mia) { { name: "Mia", year_group: "Year 2" } }
    let(:jack) { { name: "Jack", year_group: "Year 5" } }
    let(:ella) { { name: "Ella", year_group: "Year 1" } }

    def save(shown:, children:)
      rows = ->(list) { list.map { |child| child.transform_keys(&:to_s) } }
      post_with_csrf("/settings/children", { "shown" => ["", *rows.call(shown)], "children" => rows.call(children) },
                     csrf: csrf)
      repo.family_settings.children
    end

    it "keeps the child the other parent added, and this parent's changes" do
      repo.save_children([mia, jack])
      expect(save(shown: [mia], children: [mia.merge(year_group: "Year 3"), ella]))
        .to eq([jack, mia.merge(year_group: "Year 3"), ella])
      expect(save(shown: [], children: [mia])).to include(jack, mia)
    end

    it "lists a child once when both parents enter them" do
      repo.save_children([mia, jack])
      older_mia = mia.merge(year_group: "Year 3")
      expect(save(shown: [], children: [older_mia])).to eq([jack, older_mia])
    end

    it "keeps both school years of one name, also when the save is sent twice" do
      both_years = [mia, mia.merge(year_group: "Year 3")]
      repo.save_children([mia])
      2.times { expect(save(shown: [mia], children: both_years)).to eq(both_years) }

      repo.save_children([mia, jack])
      expect(save(shown: [mia], children: both_years)).to contain_exactly(jack, *both_years)
    end

    it "shows everyone when the two lists together are too long" do
      repo.save_children([mia, *(1..5).map { |digit| { name: "Kid#{digit}", year_group: "Year 1" } }])
      save(shown: [mia], children: [mia, ella])

      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("You can save up to 6 children", 'value="Kid5"', 'value="Ella"')
      expect(repo.family_settings.children.size).to eq(6)
    end
  end
end
