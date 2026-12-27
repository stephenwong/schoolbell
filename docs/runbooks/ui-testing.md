# Runbook: Testing the UI

The UI is tested in a real headless Chrome at phone, tablet and desktop width. The app runs with made-up data and an in-memory database, so you need no Google account or API key. [ADR-025](../adr/025-real-browser-ui-specs.md) explains why it works this way.

Use this guide when you change anything in `views/`, `public/css/` or `public/js/`, or when a browser spec fails.

## Set up once

Download a headless copy of Chrome (about 280 MB, needs Node.js):

```bash
npx --yes @puppeteer/browsers install chrome-headless-shell@stable --path ~/.cache/schoolbell-chrome
```

To use a different copy, set `CHROME_PATH` to its full path.

Then check that it works:

```bash
bundle exec rspec spec/browser/interactions_spec.rb
```

Verify: the summary says `0 failures` and does **not** mention `pending`. Pending means Chrome wasn't found and nothing was tested.

## Run the tests

| To run | Command |
|---|---|
| All browser specs, one at a time (about 1½ minutes) | `bundle exec rspec spec/browser` |
| All browser specs, four files at a time (about 45 seconds) | See below |
| One file | `bundle exec rspec spec/browser/search_spec.rb` |
| One example, by line number | `bundle exec rspec spec/browser/interactions_spec.rb:19` |
| All browser specs, saving screenshots | `SCREENSHOTS=1 bundle exec rspec spec/browser` |
| Everything but the browser specs (about 15 seconds) | `bundle exec rspec --exclude-pattern 'spec/browser/**/*_spec.rb'` |
| Everything | `bundle exec rspec` |

To run the browser specs four files at a time, as CI does:

```bash
ls -S spec/browser/*_spec.rb | SKIP_COVERAGE_MINIMUM=1 xargs -P 4 -n 1 bundle exec rspec
```

There is one summary per file, so look for failures in each. If the reports are mixed together, run the file that failed on its own.

Running only a few specs ends with a coverage warning and a failing exit code. That is expected: the 95% minimum only makes sense for the whole suite, with or without the browser specs. Go by the `examples, failures, pending` line.

## Every time you change the UI

1. **Write the failing spec first**, in `spec/browser/` ([how](#write-a-browser-spec)).
2. **Make the change** and run that file until it passes.
3. **Take screenshots** of every page. They are saved in `tmp/screenshots/`, which git ignores.

   ```bash
   SCREENSHOTS=1 bundle exec rspec spec/browser
   ```

4. **Open the images** of every page you affected, at all three widths. Look for cut-off text, above all inside cards.

   | Image | Shows |
   |---|---|
   | `<page>-<width>.png`, such as `events-phone.png` | The page as first seen |
   | `<page>-<width>-open.png` | The same page with its menus, edit forms and newsletters opened |
   | `week-<state>-<width>.png` | This week when full, quiet, in the holidays, after Mark done, after Copy as text is refused, and in the demo, all at 360 wide too |
   | `week-print.pdf` | The printout of This week |
   | `guide-*.png` and `search-*.png` | The Getting started card, and search |

5. **Capture any state the images miss**, such as the Skipped tab or the merge dialog ([how](#capture-a-state-the-images-miss)).
6. **Check on a real phone** if you changed a font, a tile, or anything that only just fits. Phones use different fonts from Linux.
7. **Show the changed images** to whoever reviews the change.

### What the specs can and can't see

| Checked for you | Only you can check |
|---|---|
| The page scrolls sideways | Text cut off inside a card, because cards hide what doesn't fit |
| Text too wide for a date or newsletter tile | Spacing, alignment and colour balance |
| An icon covering the weekday, or the Actions menu off the screen | Any tab, dialog or message that no spec opens |
| Files that fail to load, and JavaScript errors | Safari and Firefox, because only Chrome is tested |
| Accessibility rules ([axe](https://github.com/dequelabs/axe-core)), at phone width only | Styles or scripts written inside the HTML, which the security policy (CSP) blocks |

## Write a browser spec

This is a complete, working spec to copy. Save it as `spec/browser/<name>_spec.rb`:

```ruby
# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Skipping an event" do
  include_context "with a real browser"

  before do
    seed_notice("1" * 64, title: "Book Fair", start_date: (Date.today + 5).iso8601)
    sign_in
    viewport(:phone)
  end

  it "counts the event as skipped and saves it" do
    page.visit "/events"
    page.find("#notice-#{"1" * 64}").click_button("Skip")

    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
    expect(deps[:repo].get_notice("1" * 64)[:status]).to eq("skipped")
  end
end
```

The helpers come from `spec/support/browser.rb` and `spec/support/fake_deps.rb`:

| Helper | What it does |
|---|---|
| `seed_notice(id, title: …)`, `seed_routine(id, …)` | Adds an event or routine. The ID must be 64 characters from `0-9` and `a-f` |
| `deps[:repo]` | Reads or saves data directly |
| `sign_in` | Signs in as a pretend parent. The `/demo` pages don't need it |
| `viewport(:phone)` | Sets the width: `:phone` (375), `:tablet` (768) or `:desktop` (1206) |
| `open_everything` | Opens every menu, edit form and newsletter |
| `layout_problems`, `failed_requests`, `axe_violations` | Lists of problems. Expect each one to `eq([])` |
| `screenshot("name")` | Saves an image, but only when `SCREENSHOTS` is set |

To keep specs reliable:

- **Let the page catch up.** `find`, `has_css?` and `has_text?` wait up to 5 seconds. Use them instead of `sleep` or retries.
- **Use `has_no_css?` to check something has gone.** It waits for that to happen. `has_css?` waits 5 seconds for the thing to appear, so checking that it is false is slow as well.
- **Check the page before the database.** A click returns before the server has replied, so wait for the visible change first.
- **Say how many you expect** when you need several: `page.all("[data-merge-select]", minimum: 2)`.
- **Use dates relative to today**, such as `Date.today + 5`. A fixed date ends up in the Past tab.
  - **For This week, fix today to a school day instead**, as `spec/browser/week_spec.rb` does. The page leaves routines out in the school holidays and on weekends.
- **Wrap buttons that ask "Are you sure?"** in `page.accept_confirm { … }`.
- **Prove the spec can fail.** Break the feature on purpose, for example by hiding the button in the CSS, and check that the spec fails for that reason.

### Cover a new page

Add one line to the list in `spec/browser/pages_spec.rb`: the path, and something that must appear on it.

```ruby
"/my-page" => %w[.my-heading],
```

That gives the page every check in the left column above, at all three widths, plus six screenshots.

### Capture a state the images miss

In a spec, get the page into that state, then save it at every width:

```ruby
BrowserHarness::VIEWPORTS.each_key do |size|
  viewport(size)
  screenshot("merge-dialog-#{size}")
end
```

## Click around with made-up data

You can use the signed-in app yourself, with no Google account or database, by pausing a browser spec. Add these lines at the end of an example, then run only that example:

```ruby
warn "Open #{page.server_url}/auth/login, then press Enter here"
$stdin.gets
```

Open the printed address in your own browser. *Find Events* and *Add to Calendar* don't work here, because Google is faked; pressing them makes the spec fail. Remove the lines before you commit.

To use the app with real Google sign-in, see [Running SchoolBell on your own machine](run-locally.md).

## When a spec fails

| You see | It means | Do this |
|---|---|---|
| `0 failures, 9 pending` and `no headless Chrome installed` | Nothing was tested | [Install Chrome](#set-up-once) |
| `Errno::ENOENT` and a path to Chrome | `CHROME_PATH` points to a missing file | Correct it, or `unset CHROME_PATH` |
| `Ferrum::BinaryNotFoundError` | `CI` is set but Chrome isn't on the `PATH` | On your own machine, `unset CI` |
| `Unable to find visible button "Skip"` | The button is missing, renamed, or hidden by CSS | Look at a screenshot of that page |
| `Ferrum::JavaScriptError` | A script crashed. This often shows up at `sign_in`, because every page loads the same scripts | Read the message for the file and line |
| `page scrolls sideways` | Something is wider than the screen | [Find the element](#find-what-is-too-wide) |
| `clipped tile`, `label past tile edge`, `icon covers` | Text doesn't fit in a date or newsletter tile | Shorten the text or resize the tile |
| `color-contrast: #notice-…` or similar | An axe rule, then the element that broke it | Fix that element |
| `503 http://…` or `blocked http://…` | A file failed to load, or never got a reply | Check its path, and that the CSP allows it |
| Passes alone but fails in the full run | Usually a check that ran before the page was ready | Use the waiting helpers above |

To see what Chrome saw, put `screenshot("debug")` just before the failing line and run with `SCREENSHOTS=1`.

### Find what is too wide

Put this before the failing line. It prints each element that passes the right edge, such as `H3.notice-title`:

```ruby
puts page.evaluate_script(<<~JS)
  [...document.querySelectorAll("body *")]
    .filter((el) => el.getBoundingClientRect().right > window.innerWidth)
    .map((el) => el.tagName + "." + el.className)
JS
```

## In CI

Browser specs run on every pull request and every push to `main`, using the Chrome already on GitHub's machine. If Chrome is missing there, the run fails instead of skipping.

They have their own step, after all the other specs, and run four files at a time. A failure in either step blocks the deploy.

- **To find a failure,** search the log for `rspec ./spec`. Output from the four files can mix, so run the named file on its own to see it clearly.
- **To find what is slow,** look for `Top 3 slowest examples`, printed for each file.
- **If browser specs start failing at random,** set `FERRUM_NAVIGATION_WAIT: "0.1"` on that step. It is how long Chrome's driver waits after each click for a page to start loading. We use 0.02 seconds to save time; 0.1 is its normal setting.

Chrome, Cuprite and axe always use their latest versions ([ADR-021](../adr/021-latest-versions-over-pinning.md)), so a new release can break a spec with no change on our side.
