# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/text_cleaner"

RSpec.describe SchoolBell::Calendar::TextCleaner do
  it "strips bare domains (#87)" do
    expect(described_class.clean("See evil.test/phish now")).to eq("See now")
    expect(described_class.clean("Visit evil.test today")).to eq("Visit today")
  end

  it "strips scheme, www, and protocol-relative URLs (#87 parity)" do
    expect(described_class.clean("See https://evil.test/x and www.evil.test/x and //evil.test/x"))
      .to eq("See and and")
  end

  it "preserves multi-label email addresses while stripping bare hosts" do
    expect(described_class.clean("Email office@school.edu.au today")).to eq("Email office@school.edu.au today")
    expect(described_class.clean("Email office@school.edu.au or visit evil.test/phish"))
      .to eq("Email office@school.edu.au or visit")
  end

  it "preserves host-like non-URL text (#87)" do
    text = "Bring form.pdf for Year 6. Version 2026.08 e.g. guides on a 3.5km walk"
    expect(described_class.clean(text)).to eq(text)
  end

  it "keeps sentences and email addresses that look like links" do
    expect(described_class.clean("Pay by 5pm.No late payments")).to eq("Pay by 5pm. No late payments")
    expect(described_class.clean("Email jane.citizen@school.example.edu.au"))
      .to eq("Email jane.citizen@school.example.edu.au")
  end
end
