# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

RSpec.describe "To-do reminders" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:calendar) { mocks[:sync_service] }
  let(:day) { (Date.today + 10).iso8601 }

  before do
    seed_notice(fp1, title: "Forms", start_date: day, action_required: "Return the form")
    csrf
    allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "ya29.refreshed" })
    allow(calendar).to receive(:add_reminder).and_return({ sync_status: "synced", cal_event_id: "r1" })
    allow(calendar).to receive(:update_reminder).and_return({ sync_status: "updated", cal_event_id: "r1" })
    allow(calendar).to receive(:remove_reminder)
  end

  def press(path, params = {}, id: fp1)
    post_with_csrf("/notices/#{id}/#{path}", params, csrf: csrf, htmx: true)
  end

  def buttons = Nokogiri::HTML(last_response.body).css(".reminder-row button").map { |b| b.text.strip }

  def saved = repo.get_notice(fp1).slice(:reminder_event_id, :reminder_date)

  def down = SchoolBell::Calendar::SyncError.new("down", status_code: 500)

  it "adds a reminder, then updates it after the date changes" do
    press("reminder")
    expect(saved).to eq(reminder_event_id: "r1", reminder_date: day)
    expect(buttons).to eq(["Remove reminder"])

    later = (Date.today + 12).iso8601
    repo.update_notice_fields(fp1, start_date: later)
    press("to_do_undo")
    expect(buttons).to eq(["Update reminder", "Remove reminder"])
    press("reminder")
    expect(saved).to eq(reminder_event_id: "r1", reminder_date: later)
  end

  it "offers only Remove once the to-do isn't open, and removes it" do
    press("reminder")
    repo.update_notice_fields(fp1, action_required: false)
    press("to_do_undo")
    expect([buttons, last_response.body]).to match([["Remove reminder"], include("out of date")])

    press("reminder")
    expect(last_response.status).to eq(422)
    press("reminder_remove")
    expect(saved[:reminder_event_id]).to be_nil
  end

  it "removes the reminder when the to-do is ticked or the event skipped" do
    %w[to_do_done skip].each do |button|
      repo.set_notice_to_do_done(fp1, nil)
      press("reminder")
      expect(calendar).to receive(:remove_reminder).with("r1")
      press(button)
      expect([last_response.status, saved[:reminder_event_id]]).to eq([200, nil])
    end
  end

  it "says so when the event was deleted just after the tick or skip was saved" do
    saves = { "to_do_done" => :set_notice_to_do_done, "skip" => :update_notice_sync }
    answers = saves.to_h do |button, save|
      seed_notice(fp1, title: "Forms", start_date: day, action_required: "Return the form", status: "pending")
      press("reminder")
      allow(repo).to receive(save).and_wrap_original do |original, *args, **options|
        original.call(*args, **options).tap { mocks[:store]["test_notices"].delete(fp1) }
      end
      press(button)
      allow(repo).to receive(save).and_call_original
      [button, [last_response.status, last_response.body]]
    end

    expect(answers.values).to all(eq([404, "Notice not found"]))
  end

  it "keeps the tick and a Remove button when Google fails" do
    press("reminder")
    allow(calendar).to receive(:remove_reminder).and_raise(down)
    press("to_do_done")
    expect(repo.get_notice(fp1)[:to_do_done_at]).not_to be_nil
    expect(saved[:reminder_event_id]).to eq("r1")
    expect([last_response.status, buttons]).to eq([502, ["Remove reminder"]])
  end

  it "takes the new entry out again if the to-do was ticked while Google was answering" do
    allow(calendar).to receive(:add_reminder) do
      repo.set_notice_to_do_done(fp1, Time.now.utc)
      { sync_status: "synced", cal_event_id: "r1" }
    end
    expect(calendar).to receive(:remove_reminder).with("r1")
    press("reminder")
    expect(saved[:reminder_event_id]).to be_nil

    repo.set_notice_to_do_done(fp1, nil)
    allow(calendar).to receive(:remove_reminder).and_raise(down)
    press("reminder")
    expect(saved[:reminder_event_id]).to eq("r1")
    expect([last_response.status, buttons]).to eq([502, ["Remove reminder"]])
    expect(last_response.body).to include("still in Google Calendar")
  end

  it "says when the sign-in has expired as well as that the reminder is still there" do
    press("reminder")
    allow(calendar).to receive(:remove_reminder)
      .and_raise(SchoolBell::Calendar::SyncError.new("no", status_code: 401))
    press("to_do_done")
    expect(last_response.body).to include("still in Google Calendar", "authorization expired")
  end

  it "shows the kept event, or nothing, if this one went while Google was answering" do
    seed_notice(fp2, title: "Kept", start_date: day)
    allow(calendar).to receive(:add_reminder) do
      repo.merge_notice_into(fp1, fp2)
      { sync_status: "synced", cal_event_id: "r1" }
    end
    press("reminder")
    expect(Nokogiri::HTML(last_response.body).at_css("article")["id"]).to eq("notice-#{fp2}")

    seed_notice(fp1, title: "Other forms", start_date: day, action_required: true, status: "pending")
    repo.update_notice_sync(fp2, status: "skipped")
    allow(calendar).to receive(:add_reminder) do
      repo.update_notice_sync(fp_non_htmx, status: "skipped")
      repo.delete_notice(fp_non_htmx)
      { sync_status: "synced", cal_event_id: "r2" }
    end
    seed_notice(fp_non_htmx, title: "Going", start_date: day, action_required: true)
    post_with_csrf("/notices/#{fp_non_htmx}/reminder", csrf: csrf, htmx: true)
    expect([last_response.status, last_response.body]).to eq([200, ""])
  end

  it "doesn't say a reminder is there when the other parent removed it during an update" do
    press("reminder")
    repo.update_notice_fields(fp1, title: "Forms again")
    allow(calendar).to receive(:update_reminder) do
      repo.clear_notice_reminder(fp1, event_id: "r1", updated_at: repo.get_notice(fp1)[:updated_at])
      { sync_status: "updated", cal_event_id: "r1" }
    end
    expect(calendar).to receive(:remove_reminder).with("r1")
    press("reminder")
    expect([saved[:reminder_event_id], buttons]).to eq([nil, ["Add reminder"]])
  end

  it "saves the link on the kept event if this one was merged away meanwhile" do
    seed_notice(fp2, title: "Kept", start_date: day)
    allow(calendar).to receive(:add_reminder) do
      repo.merge_notice_into(fp1, fp2)
      { sync_status: "synced", cal_event_id: "r1" }
    end
    allow(calendar).to receive(:remove_reminder).and_raise(down)
    press("reminder")
    expect(repo.get_notice(fp2)[:reminder_event_id]).to eq("r1")
  end

  describe "ticking from This week" do
    before { press("reminder") }

    def tick(return_to: "/week")
      post_with_csrf("/notices/#{fp1}/to_do_done", { "return_to" => return_to }, csrf: csrf)
      [last_response.status, last_response.headers["location"]]
    end

    def while_removing(error: nil)
      allow(calendar).to receive(:remove_reminder) do
        yield if block_given?
        raise error if error
      end
    end

    def unlink = repo.clear_notice_reminder(fp1, event_id: "r1", updated_at: repo.get_notice(fp1)[:updated_at])

    def delete_event
      unlink
      repo.update_notice_sync(fp1, status: "skipped")
      repo.delete_notice(fp1)
    end

    let(:back) { [302, "/week?done=#{fp1}"] }
    let(:card) { [302, "/events?tab=pending#notice-#{fp1}"] }
    let(:expired) { SchoolBell::Calendar::SyncError.new("no", status_code: 401) }

    it "comes back once the reminder is gone" do
      expect([tick, saved[:reminder_event_id]]).to eq([back, nil])
    end

    it "opens the event's card, with the tick saved, while the reminder link is kept" do
      cases = {
        "Google failed" => -> { while_removing(error: down) },
        "sign-in expired" => -> { while_removing(error: expired) },
        "no calendar access" => lambda do
          allow(mocks[:oauth]).to receive(:refresh_access_token).and_raise(SchoolBell::Auth::InvalidGrantError, "no")
        end,
        "changed meanwhile" => lambda do
          allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "ya29.refreshed" })
          while_removing { repo.update_notice_fields(fp1, title: "New forms") }
        end
      }
      went = cases.transform_values do |set_up|
        repo.set_notice_to_do_done(fp1, nil)
        set_up.call
        [tick, repo.get_notice(fp1)[:to_do_done_at].nil?, saved[:reminder_event_id]]
      end
      expect(went).to eq(cases.transform_values { [card, false, "r1"] })
    end

    it "opens the tab and years that the card is under now" do
      repo.save_children([{ name: "Mia", year_group: "Year 2" }])
      while_removing(error: down) do
        repo.update_notice_fields(fp1, year_groups: ["Year 5"])
        repo.update_notice_sync(fp1, status: "approved")
      end
      expect(tick).to eq([302, "/events?tab=approved&all=1#notice-#{fp1}"])
    end

    it "comes back if the reminder or the whole event went while Google was answering" do
      cases = {
        "reminder removed" => -> { unlink },
        "merged" => lambda do
          unlink
          repo.merge_notice_into(fp1, fp2)
        end,
        "deleted" => -> { delete_event }
      }
      went = cases.keys.product([nil, down, expired]).to_h do |name, error|
        mocks[:store]["test_notices"].clear
        seed_notice(fp1, title: "Forms", start_date: day, action_required: "Return the form")
        seed_notice(fp2, title: "Kept", start_date: day)
        repo.save_notice_reminder(fp1, event_id: "r1", date: day, text: "Forms")
        while_removing(error: error, &cases[name])
        [[name, error&.message], tick]
      end
      expect(went.values.uniq).to eq([back]), went.inspect
    end

    it "comes back if the event was deleted just after the tick was saved" do
      allow(repo).to receive(:set_notice_to_do_done).and_wrap_original do |save, *args|
        save.call(*args).tap { delete_event }
      end
      expect([tick, repo.get_notice(fp1)]).to eq([back, nil])
    end

    it "still sends any other plain form to reconnect when the sign-in has expired" do
      while_removing(error: expired)
      expect(tick(return_to: "/routines")).to eq([302, "/auth/login?reconsent=1"])
    end
  end

  describe "an event that has one" do
    before { press("reminder") }

    # Every route that can take an event away.
    it "can't be deleted, merged away or made a routine, and bulk buttons pass over it" do
      seed_notice(fp2, title: "Other", start_date: day)
      repo.flag_notice_possible_duplicate_if_pending_unlinked(fp1, target_fingerprint: fp2, target_title: "Other")

      press("merge", { "target_fingerprint" => fp2 })
      expect([last_response.status, last_response.body]).to match([422, include("reminder")])
      expect(repo.get_notice(fp1)[:possible_duplicate_of]).to eq(fp2)
      post_with_csrf("/notices/merge_batch", { "target_fingerprint" => fp2, "source_fingerprints" => [fp1] },
                     csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      press("convert_to_routine")
      expect([last_response.status, last_response.body]).to match([422, include("reminder")])
      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect([repo.get_notice(fp1)[:status], last_response.body]).to match(["pending", include("Kept 1 event")])

      repo.update_notice_sync(fp1, status: "skipped")
      press("delete")
      expect(last_response.status).to eq(422)
      post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
      expect(repo.get_notice(fp1)).not_to be_nil
    end

    it "lets a warning about an event already merged in clear" do
      seed_notice(fp2, title: "Other", start_date: day)
      repo.merge_notice_into(fp2, fp1)
      repo.flag_notice_possible_duplicate_if_pending_unlinked(fp1, target_fingerprint: fp2, target_title: "Other")
      press("merge", { "target_fingerprint" => fp2 })
      expect([last_response.status, repo.get_notice(fp1)[:possible_duplicate_of]]).to eq([200, ""])
    end
  end

  it "offers no reminder buttons in the demo" do
    get "/demo"
    expect(last_response.body).not_to include("reminder_remove", "Add reminder")
  end
end
