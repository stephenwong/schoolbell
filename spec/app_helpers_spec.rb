# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/app_helpers"

RSpec.describe SchoolBell::AppHelpers do
  subject(:helper) do
    Object.new.tap { |obj| obj.extend(described_class) }
  end

  describe "#sanitize_notice_params" do
    it "clears end_date when earlier than start_date" do
      result = helper.sanitize_notice_params(
        "title" => "Sports Day",
        "start_date" => "2026-09-20",
        "end_date" => "2026-09-18"
      )

      expect(result["end_date"]).to be_nil
    end

    it "clears end_time on same-day events when less than or equal to start_time" do
      result = helper.sanitize_notice_params(
        "title" => "Assembly",
        "start_date" => "2026-09-20",
        "end_date" => "2026-09-20",
        "start_time" => "10:00",
        "end_time" => "09:30"
      )

      expect(result["end_time"]).to be_nil
    end

    it "strips Unicode BiDi override characters from text fields" do
      result = helper.sanitize_notice_params(
        "title" => "Hello \u202EWorld\u202C",
        "start_date" => "2026-09-20",
        "location" => "Hall \u2066Main\u2069"
      )

      expect(result["title"]).to eq("Hello World")
      expect(result["location"]).to eq("Hall Main")
    end

    it "repeatedly strips nested HTML tags and stray angle brackets" do
      result = helper.sanitize_notice_params(
        "title" => "<scr<script>ipt>Sports Day",
        "start_date" => "2026-09-20",
        "location" => "Hall <img src=x"
      )

      expect(result["title"]).not_to include("<", ">", "<script")
      expect(result["title"]).to eq("iptSports Day")
      expect(result["location"]).to eq("Hall img src=x")
    end
  end
end
