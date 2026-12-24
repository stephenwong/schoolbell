# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Layout with unusual text and screen sizes" do
  include_context "with a real browser"

  let(:long_address) { "communications@wattlegroveprimary.example.edu.au" }
  let(:event) { "#notice-#{"1" * 64}" }

  before do
    deps[:repo].finish_guide("sub-parent-1")
    sign_in
    viewport(:phone)
  end

  def resize(width, height = 850) = page.current_window.resize_to(width, height)

  def style(selector, property)
    page.evaluate_script("getComputedStyle(document.querySelector(#{selector.to_json})).#{property}")
  end

  def spill(selector)
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(#{selector.to_json})).map((el) => el.scrollWidth - el.clientWidth).filter((by) => by > 0)
    JS
  end

  def save_newsletter(sha, heading, date = nil)
    deps[:repo].save_newsletter(sha, status: "ok", source_url: "https://school.example.edu.au/enews?nid=1",
                                     newsletter_heading: heading, newsletter_heading_date: date)
  end

  def line_counts(selector)
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(#{selector.to_json})).map((el) => {
        const word = document.createRange();
        word.selectNodeContents(el);
        return el.textContent + " " + word.getClientRects().length;
      })
    JS
  end

  it "keeps a long address or link inside the card, the edit form and the merge dialog" do
    seed_notice("1" * 64, title: "Canteen#{"volunteers" * 5}", start_date: (Date.today + 5).iso8601,
                          location: long_address, action_required: "RSVP to #{long_address}",
                          source_quote: "Email #{long_address} to help",
                          mentions: [{ quote: "Bring a plate" }, { quote: "Helpers wanted" }])
    seed_notice("2" * 64, title: "Canteen", start_date: (Date.today + 6).iso8601,
                          location: "https://#{"meet" * 15}.example/")
    resize(320)
    page.visit "/events"
    narrower = page.evaluate_script(<<~JS)
      (() => { const row = document.querySelector("#{event} .notice-row");
               return row.clientWidth - row.querySelector(".mentions-drawer").offsetWidth; })()
    JS
    expect(narrower).to be <= 1
    page.find(event).click_button("Edit")
    [320, 375].each do |width|
      resize(width)
      expect(layout_problems).to eq([]), "edit form at #{width}px: #{layout_problems}"
      expect(spill(".notice-card, .edit-drawer-content")).to eq([]), "edit form at #{width}px"
    end

    page.find(event).click_button("Edit")
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.all("[data-merge-select]", minimum: 2).each(&:check)
    page.click_button("Compare & merge")
    [320, 375].each do |width|
      resize(width)
      expect(spill(".merge-dialog-body")).to eq([]), "merge dialog at #{width}px"
    end
  end

  it "wraps a long routine term instead of scrolling sideways" do
    seed_routine("a" * 64, title: "Swimming", year_groups: [], start_date: nil, end_date: nil,
                           effective_label: "Every second week for #{"Stage 2 " * 6}")
    resize(320)
    page.visit "/routines"
    expect(page.has_css?(".week-divider-label", text: /every second week/i)).to be(true)
    expect(layout_problems).to eq([])
  end

  it "never splits the short words on a tile or a newsletter link, however large the text" do
    save_newsletter("a" * 64, "Newsletter 14th December, Term 4 Week 10", "2026-12-14")
    seed_routine("a" * 64, title: "Library Day", year_groups: [], days_of_week: %w[MO WE], newsletter_sha256: "a" * 64)
    page.visit "/routines"
    page.execute_script("document.documentElement.style.fontSize = '200%'")
    expect(line_counts(".date-month, .newsletter-source-prefix")).to eq(["WEEKLY 1", "From: 1"])
  end

  it "never splits the words of a skipped event to fit its buttons beside them" do
    seed_notice("1" * 64, title: "Environmental", status: "skipped", start_date: (Date.today + 5).iso8601)
    seed_notice("2" * 64, title: "Canteen", start_date: (Date.today + 6).iso8601)
    whole_words = lambda do |width|
      resize(width)
      expect(line_counts(".skipped-info .badge, .skipped-title")).to eq(["Skipped 1", "Environmental 1"])
    end
    page.visit "/events?tab=skipped"
    [320, 375].each(&whole_words)
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.find("[data-status-filter=skipped]").click
    [320, 375].each(&whole_words)
  end

  it "keeps newsletter items clear of their badges, and an unbroken title inside its card" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    save_newsletter("a" * 64, "WGPS_Newsletter_Term4_Week10_2026")
    save_newsletter("b" * 64, "Newsletter 26th October, Term 4 Week 3", "2026-10-26")
    seed_notice("1" * 64, title: "Kindergarten 2027 orientation morning tea", year_groups: ["Year 6"],
                          start_date: (Date.today + 9).iso8601, newsletter_sha256: "b" * 64,
                          newsletter_sha256s: ["b" * 64, "a" * 64])
    seed_notice("2" * 64, title: "Canteen", start_date: (Date.today + 10).iso8601, newsletter_sha256: "b" * 64)
    page.visit "/newsletters"
    open_everything
    muted, counted = [".nl-item.is-not-counted", ".nl-item:not(.is-not-counted)"].map do |row|
      [style("#{row} .newsletter-item-link", "color"), style("#{row} .newsletter-item-link", "fontWeight")]
    end
    expect([muted.last, counted.last]).to eq(%w[400 600])
    expect(muted.first).not_to eq(counted.first)
    [375, 541, 600, 700, 1206].each do |width|
      resize(width)
      columns = style(".nl-header-grid", "gridTemplateColumns").split.size
      expect(columns == 2).to be(width <= 640), "newsletter header at #{width}px"
      expect(spill(".nl-title")).to eq([])
      expect(names_under_badges).to eq([])
    end
  end

  it "keeps newsletter badges inside their row when the browser's own text size is Very large" do
    save_newsletter("a" * 64, "Newsletter 19th October, Term 4 Week 2", "2026-10-19")
    seed_notice("1" * 64, title: "P&C Meeting", start_date: (Date.today + 9).iso8601,
                          newsletter_sha256: "a" * 64, newsletter_sha256s: ["a" * 64])
    page.driver.browser.page.command("Page.setFontSizes", fontSizes: { standard: 24 })
    page.visit "/newsletters"
    open_everything
    [541, 600, 700, 1206].each do |width|
      resize(width)
      expect(spill(".nl-item")).to eq([])
      expect(names_under_badges).to eq([])
    end
  ensure
    page.driver.browser.page.command("Page.setFontSizes", fontSizes: { standard: 16 })
  end

  it "gives the routine form's note the full width of the form, not one narrow column" do
    resize(1206)
    page.visit "/routines"
    page.click_button("+ Add Routine")
    note, form = [".form-note", ".form-grid"].map do |part|
      page.evaluate_script("document.querySelector('#add-routine-drawer #{part}').getBoundingClientRect().width")
    end
    expect(note).to be_within(1).of(form)
  end

  it "keeps the guide's buttons inside its card when the browser's own text size is very large" do
    page.reset!
    page.driver.browser.page.command("Page.setFontSizes", fontSizes: { standard: 32 })
    page.visit "/demo"
    [320, 375, 1206].each do |width|
      resize(width)
      outside = page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll(".guide .btn")).filter((button) =>
          button.getBoundingClientRect().right > button.closest(".guide").getBoundingClientRect().right
        ).map((button) => button.innerText)
      JS
      expect(outside).to eq([]), "at #{width}px: #{outside}"
    end
    expect(page.has_css?(".guide .btn", minimum: 2)).to be(true)
  ensure
    page.driver.browser.page.command("Page.setFontSizes", fontSizes: { standard: 16 })
  end

  def names_under_badges
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".nl-item")).filter((row) => {
        const name = document.createRange();
        name.selectNodeContents(row.querySelector(".newsletter-item-link"));
        return Array.from(name.getClientRects()).some((text) =>
          Array.from(row.querySelectorAll(".nl-item-tags > *")).some((badge) => {
            const box = badge.getBoundingClientRect();
            return text.right > box.left && text.left < box.right && text.bottom > box.top + 2 && text.top < box.bottom - 2;
          }));
      }).map((row) => row.innerText)
    JS
  end

  it "shows where the keyboard is on a ticked day, and keeps the newsletter pill round" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_routine("a" * 64, title: "Library Day", year_groups: [], days_of_week: ["MO"])
    page.visit "/routines"
    tab_to(".year-reset")
    expect(focus_outline).to eq("2px solid rgb(15, 118, 110)")
    page.find("#routine-#{"a" * 64}").click_button("Edit")
    tab_to("#routine-#{"a" * 64} .day-chip input:checked")
    ring = page.evaluate_script("getComputedStyle(document.activeElement).outlineColor")
    chip = page.evaluate_script("getComputedStyle(document.activeElement.closest('.day-chip')).backgroundColor")
    expect(ring).not_to eq(chip)

    page.visit "/demo/newsletters"
    before = style(".nl-expand-pill", "borderRadius")
    tab_to(".nl-expand-pill")
    expect(style(".nl-expand-pill", "borderRadius")).to eq(before)
  end

  # The latest event comes first, so event 1 is after event 2.
  it "goes on to the next card when Tab follows Skip" do
    (1..3).each { |day| seed_notice(day.to_s * 64, title: "Event #{day}", start_date: (Date.today + day).iso8601) }
    checked = { start_date: (Date.today + 4).iso8601, status: "approved", needs_review: true }
    seed_notice("4" * 64, title: "Checked", **checked)
    page.visit "/events"
    expect(style("#notice-#{"4" * 64}", "borderLeftColor")).to eq("rgb(234, 179, 8)")
    { 1206 => %w[left right], 600 => %w[top bottom], 375 => %w[top bottom] }.each do |width, (edge, of)|
      resize(width)
      clear = page.evaluate_script(<<~JS)
        (() => { const card = document.querySelector("#notice-#{"1" * 64}");
                 return card.querySelector(".notice-quick-actions").getBoundingClientRect().#{edge} >=
                        card.querySelector(".notice-title").getBoundingClientRect().#{of}; })()
      JS
      expect(clear).to be(true), "card buttons at #{width}px"
    end
    page.execute_script("document.querySelector('#notice-#{"2" * 64} [hx-post$=skip]').focus()")
    page.driver.browser.keyboard.type(:Enter)
    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
    page.driver.browser.keyboard.type(:Tab)
    expect(page.evaluate_script("document.activeElement.closest('.notice-card')?.id")).to eq("notice-#{"1" * 64}")
  end

  it "dims a button that can't be pressed yet, with fewer than 2 or more than 10 ticked" do
    11.times { |day| seed_notice(format("%064x", day), title: "Event #{day}", start_date: (Date.today + day).iso8601) }
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    boxes = page.all("[data-merge-select]", count: 11)
    opacities = boxes.first(2).map do |box|
      box.check
      style(".merge-bar .btn-primary", "opacity").to_f
    end
    expect(opacities).to match([be < 0.6, eq(1.0)])
    enabled = boxes.drop(2).map do |box|
      box.check
      !page.find("[data-merge-open]", visible: :all).disabled?
    end
    expect(enabled).to eq(([true] * 8) + [false])
    fonts = page.evaluate_script("Array.from(document.querySelectorAll('button'), " \
                                 "(button) => getComputedStyle(button).fontFamily)")
    expect(fonts.uniq).to eq([style("body", "fontFamily")])
  end

  it "keeps the merge bar off whatever the keyboard is on" do
    save_newsletter("a" * 64, "Newsletter 14th December, Term 4 Week 10", "2026-12-14")
    12.times do |index|
      seed_notice(format("%064x", index), title: "Event #{index}", start_date: (Date.today + index).iso8601,
                                          newsletter_sha256: "a" * 64, location: ("Hall" if index.even?),
                                          source_quote: ("Bring a hat and a water bottle." if (index % 3).zero?))
    end
    resize(1206, 700)
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    covered = Array.new(60) do
      page.driver.browser.keyboard.type(:Tab)
      page.evaluate_script(<<~JS)
        (() => {
          const on = document.activeElement.getBoundingClientRect();
          const bar = document.querySelector(".merge-bar").getBoundingClientRect();
          if (document.activeElement.closest(".merge-bar, body > :not(.container)")) return 0;
          const across = Math.min(on.right, bar.right) - Math.max(on.left, bar.left);
          return across <= 0 ? 0 : Math.max(0, Math.min(on.bottom, bar.bottom) - Math.max(on.top, bar.top)) / on.height;
        })()
      JS
    end
    expect(covered.max).to be < 0.5
  end

  it "says how many events can be merged at once" do
    2.times { |index| seed_notice(index.to_s * 64, title: "Event #{index}", start_date: Date.today.iso8601) }
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    expect(page.find("[data-merge-bar]").text).to include("0 selected (choose 2 to 10)")
    expect(layout_problems).to eq([])
  end

  it "keeps skipped rows slim on a phone, and the dash of an undated event in the middle of its tile" do
    seed_notice("1" * 64, title: "Book Fair", start_date: Date.today.iso8601, status: "skipped")
    page.visit "/events?tab=skipped"
    expect(style(".notice-card-skipped", "paddingTop")).to eq("8px")

    page.visit "/demo"
    above, below = page.evaluate_script(<<~JS)
      (() => { const tile = Array.from(document.querySelectorAll(".date-tile")).find((el) => !el.querySelector(".date-weekday"));
               const dash = tile.querySelector(".date-day").getBoundingClientRect();
               return [dash.top - tile.querySelector(".date-month").getBoundingClientRect().bottom,
                       tile.getBoundingClientRect().bottom - dash.bottom]; })()
    JS
    expect(above).to be_within(3).of(below)
  end

  it "keeps headings readable when the browser's text is twice the size" do
    page.visit "/demo"
    page.execute_script("document.documentElement.style.fontSize = '200%'")
    overlapping = page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".guide-step h4")).filter((el) =>
        parseFloat(getComputedStyle(el).lineHeight) < parseFloat(getComputedStyle(el).fontSize)).map((el) => el.textContent.trim())
    JS
    expect(page.has_css?(".guide-step h4")).to be(true)
    expect(overlapping).to eq([])
  end
end
