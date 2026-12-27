# frozen_string_literal: true

# How long Ferrum waits after each click for a page load to begin. Its default is 0.1s.
ENV["FERRUM_NAVIGATION_WAIT"] ||= "0.02"

require "capybara"
require "capybara/cuprite"
require "fileutils"

# Drives a real headless Chrome against the in-memory fake-deps app (ADR-025).
module BrowserHarness
  VIEWPORTS = { phone: [375, 800], tablet: [768, 900], desktop: [1206, 900] }.freeze
  LOCAL_CHROME = File.join(Dir.home, ".cache/schoolbell-chrome/**/chrome-headless-shell")
  AXE_JS = File.join(Gem.loaded_specs.fetch("axe-core-api").full_gem_path, "node_modules/axe-core/axe.min.js")
  SCREENSHOT_DIR = File.expand_path("../../tmp/screenshots", __dir__)
  APP_LOCK = Mutex.new
  LAYOUT_JS = <<~JS
    (() => {
      const problems = [];
      const shown = (el) => el.getClientRects().length > 0;
      const textBox = (el) => {
        const range = document.createRange();
        range.selectNodeContents(el);
        return range.getBoundingClientRect();
      };
      if (document.documentElement.scrollWidth > window.innerWidth) problems.push("page scrolls sideways");
      document.querySelectorAll(".date-tile, .nl-tile").forEach((el) => {
        if (shown(el) && el.scrollWidth > el.clientWidth) problems.push("clipped tile: " + el.innerText.replace(/\\n/g, " "));
      });
      document.querySelectorAll(".date-month").forEach((el) => {
        if (shown(el) && textBox(el).right > el.getBoundingClientRect().right) problems.push("label past tile edge: " + el.innerText);
      });
      document.querySelectorAll("details[open] > .toolbar-menu-panel").forEach((el) => {
        const r = el.getBoundingClientRect();
        if (r.left < 0 || r.right > window.innerWidth) problems.push("Actions menu off-screen");
      });
      document.querySelectorAll(".notice-media").forEach((el) => {
        const text = el.querySelector(".date-weekday"), icon = el.querySelector(".event-icon");
        if (!text || !icon || !shown(text) || !shown(icon)) return;
        const a = textBox(text), b = icon.getBoundingClientRect();
        const apart = a.right <= b.left || a.left >= b.right || a.bottom <= b.top || a.top >= b.bottom;
        if (!apart) problems.push("icon covers: " + text.innerText);
      });
      return problems;
    })()
  JS

  class << self
    attr_accessor :current_app

    # CI returns nil so Ferrum finds the runner's Chrome on PATH and raises if it is missing.
    def chrome_path
      return ENV["CHROME_PATH"] if ENV["CHROME_PATH"]
      return if ENV["CI"]

      Dir[LOCAL_CHROME].select { |path| File.file?(path) }.max
    end

    def available? = !ENV["CI"].nil? || !chrome_path.nil?

    def session = @session ||= Capybara::Session.new(:schoolbell_chrome, Capybara.app)
  end
end

# One server for the whole run; each example swaps in its own app. Requests are
# serialised because FakeFirestore is not thread-safe and Chrome loads assets in parallel.
Capybara.app = ->(env) { BrowserHarness::APP_LOCK.synchronize { BrowserHarness.current_app.call(env) } }
Capybara.server = :puma, { Silent: true }
Capybara.server_host = "127.0.0.1"
Capybara.default_max_wait_time = 5 # also the limit for the axe run
Capybara.register_driver(:schoolbell_chrome) do |app|
  Capybara::Cuprite::Driver.new(
    app, browser_path: BrowserHarness.chrome_path, js_errors: true, timeout: 15, process_timeout: 20,
         raise_on_unhandled_modal: true, browser_options: { "no-sandbox" => nil }
  )
end

RSpec.shared_context "with a real browser" do
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:mocks) { built[1] }
  let(:page) { BrowserHarness.session }

  # Server replies that a test is holding back. Closing the queue frees any still waiting.
  let(:held_replies) { Queue.new }

  before do
    skip "no headless Chrome installed (see README, Testing)" unless BrowserHarness.available?

    allow(mocks[:oauth]).to receive(:oauth_token_record).and_return(nil)
    BrowserHarness.current_app = SchoolBell::App.rack_app(deps)
  end

  after { page.reset! if BrowserHarness.available? }
  # Declared last, so it runs first: the reset needs the held replies to finish.
  after { held_replies.close }

  # The harness runs one request at a time. A slow reply lets go of that lock while it
  # waits, as the real server would, until the test does `held_replies << true`.
  def wait_without_the_lock
    BrowserHarness::APP_LOCK.unlock
    held_replies.pop
    BrowserHarness::APP_LOCK.lock
    yield
  end

  # Signs in by calling the app directly and handing Chrome the session cookie, which
  # saves drawing an Events page. `in_browser` goes through Chrome, as a parent would.
  def sign_in(in_browser: false)
    stub_oauth_callback(mocks[:oauth], sub: "sub-parent-1", email: "parent1@household.test",
                                       refresh_token_present: true, access_token: "ya29.test")
    allow(mocks[:oauth]).to receive(:authorization_url).and_return(
      url: "/auth/callback?code=auth-code&state=s1", state: "s1", nonce: "n1", code_verifier: "cv1"
    )
    return page.visit("/auth/login") if in_browser

    client = Rack::MockRequest.new(Capybara.app)
    login = client.get("/auth/login")
    callback = client.get(login["location"], "HTTP_COOKIE" => session_cookie(login))
    expect(callback.status).to eq(302)
    name, value = session_cookie(callback).split("=", 2)
    page.driver.browser.cookies.set(name: name, value: value, domain: Capybara.server_host,
                                    httpOnly: true, sameSite: "Lax")
  end

  def session_cookie(response) = Array(response["set-cookie"]).join("\n")[/__session=[^;]*/]

  # Turns on Select events in the Actions menu, then ticks the events named.
  def start_merging(*titles)
    page.find("summary", text: "Actions").click
    page.click_button("Select events")
    titles.each { |title| page.find("[aria-label='Select #{title}']").check }
  end

  def viewport(name) = page.current_window.resize_to(*BrowserHarness::VIEWPORTS.fetch(name))

  # Opens menus, edit forms, and newsletter trays, which are closed or hidden at rest.
  def open_everything
    page.execute_script(<<~JS)
      document.querySelectorAll("details").forEach((el) => { el.open = true; });
      document.querySelectorAll("[data-edit-drawer]").forEach((el) => { el.hidden = false; });
      document.querySelectorAll("[data-newsletter-toggle][aria-expanded=false]").forEach((el) => { el.click(); });
    JS
  end

  # Requests that errored, or never got a response (for example, blocked by the CSP).
  def failed_requests
    failed = page.driver.browser.network.traffic.reject { |r| r.unknown || (r.response && r.response.status < 400) }
    failed.map { |r| "#{r.response&.status || "blocked"} #{r.url}" }
  end

  # Presses Tab until the element has the focus, as a keyboard user would.
  def tab_to(selector)
    90.times do
      page.driver.browser.keyboard.type(:Tab)
      break if page.evaluate_script("document.activeElement === document.querySelector(#{selector.to_json})")
    end
    expect(page.evaluate_script("document.querySelector(#{selector.to_json}).matches(':focus-visible')")).to be(true)
  end

  # The key repeats wherever the first press has moved the focus.
  def hold_enter_on(selector)
    page.execute_script("document.querySelector(#{selector.to_json}).focus()")
    enter = { key: "Enter", code: "Enter", windowsVirtualKeyCode: 13 }
    down = { type: "keyDown", text: "\r" }
    [down, { **down, autoRepeat: true }, { type: "keyUp" }].each do |event|
      page.driver.browser.page.command("Input.dispatchKeyEvent", **enter, **event)
    end
  end

  # The browser draws its own ring, so only ours proves that our rule is there.
  def focus_outline
    ring = "(({ outlineWidth, outlineStyle, outlineColor }) => [outlineWidth, outlineStyle, outlineColor].join(' '))"
    page.evaluate_script("#{ring}(getComputedStyle(document.activeElement))")
  end

  def layout_problems
    page.evaluate_script(BrowserHarness::LAYOUT_JS)
  end

  # The page's dotted background is hidden meanwhile, because axe skips the contrast of any
  # text in front of a pattern.
  def axe_violations
    page.driver.browser.page.command("Runtime.evaluate", expression: File.read(BrowserHarness::AXE_JS))
    page.execute_script("document.body.style.backgroundImage = 'none'")
    page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1];
      axe.run().then((r) => {
        document.body.style.backgroundImage = "";
        done(r.violations.map((v) => v.id + ": " + v.nodes.map((n) => n.target.join(" ")).join(", ")));
      });
    JS
  end

  # full: false gives only what is on screen, with the bar for selected events where a parent sees it.
  def screenshot(name, full: true)
    return unless ENV["SCREENSHOTS"]

    FileUtils.mkdir_p(BrowserHarness::SCREENSHOT_DIR)
    path = File.join(BrowserHarness::SCREENSHOT_DIR, "#{name}.png")
    return page.driver.save_screenshot(path, full: true) if full

    # Ferrum's own would show the top of the page, which is blank once scrolled away.
    shot = page.driver.browser.page.command("Page.captureScreenshot", format: "png")
    File.binwrite(path, shot.fetch("data").unpack1("m"))
  end
end
