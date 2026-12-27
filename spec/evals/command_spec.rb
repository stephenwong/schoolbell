# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../spec_helper"
require_relative "../../evals/lib/command"

RSpec.describe SchoolBell::Evals::Command do
  let(:folder) { Dir.mktmpdir }
  let(:output) { StringIO.new }
  let(:env) { { "OPENROUTER_API_KEY" => "or-key" } }
  let(:open_router) { "https://openrouter.ai/api/v1/chat/completions" }

  # A second model to compare Muse Ember with, whichever one the app really uses.
  before do
    setups = YAML.safe_load_file(SchoolBell::Evals::Setup::FILE)
    setups["readers"].each_value { |entry| entry.delete("live") }
    setups["readers"]["old-model"] = { "live" => true, "model" => "example/old-model", "estimate_usd" => 0.012 }
    file = File.join(folder, "models.yml")
    File.write(file, YAML.dump(setups))
    stub_const("SchoolBell::Evals::Setup::FILE", file)
  end

  after { FileUtils.remove_entry(folder) }

  def run(*arguments, answer: "y\n")
    described_class.new(arguments, input: StringIO.new(answer), output: output, env: env, private_folder: folder,
                                   key_file: File.join(folder, "none")).run
  end

  def report(name = "muse-ember-high") = File.read(File.join(folder, "results", "#{name}.md"))

  # A private newsletter, copied from a made-up one.
  def add_newsletter(kind, name: kind)
    copy = File.join(folder, "newsletters", name)
    FileUtils.mkdir_p(File.dirname(copy))
    FileUtils.cp_r(File.join(described_class::EXAMPLES, "made-up-term2-week4"), copy)
    key = File.join(copy, "key.yml")
    File.write(key, File.read(key).sub("kind: example", "kind: #{kind}"))
  end

  def event(title, date, time = nil, **fields)
    { "title" => title, "start_date" => date, "start_time" => time, "confidence" => 0.9,
      "source_quote" => title }.merge(fields.transform_keys(&:to_s))
  end

  let(:right_answer) do
    library = { "title" => "Library", "days_of_week" => ["MO"], "year_groups" => ["Year 2"], "confidence" => 0.9,
                "source_quote" => "Year 2 borrow books every Monday" }
    { "newsletter_title" => "Week 4", "routines" => [library], "events" => [
      event("Athletics Carnival", "2027-05-26", "09:00"), event("Medical forms due", "2027-06-01"),
      event("Book Fair", "2027-06-03", "08:15"), event("Year 5 Camp", "2027-06-09", end_date: "2027-06-11")
    ] }
  end

  def calls_to(model, url = open_router)
    stub_request(:post, url).with { |request| JSON.parse(request.body)["model"] == model }
  end

  def reply(answer, cost: 0.003)
    { status: 200, body: { provider: "Google", usage: { cost: cost },
                           choices: [{ finish_reason: "stop", message: { content: answer.to_json } }] }.to_json }
  end

  def muse = calls_to("meta/muse-ember-1.1")

  def live = calls_to("example/old-model")

  def muse_says(answer, **) = muse.to_return(reply(answer, **))

  def live_says(answer) = live.to_return(reply(answer, cost: 0.008))

  it "passes a model that is right about every newsletter, then scores it again for free" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    muse_says(right_answer)
    live_says(right_answer)

    expect(run("muse-ember-high", "--all")).to eq(0)
    expect(output.string).to include("6 calls to muse-ember-high and 6 calls to old-model", "$2",
                                     "muse-ember-high PASSES")
    expect(report).to include("| Cost | 0.30c | 0.80c |", "## held_back (held back)", "No mistakes.")

    WebMock.reset!
    expect(run("muse-ember-high", "--all", answer: "")).to eq(0)
    expect(output.string).to include("costs nothing")
  end

  it "sends each newsletter as the app would on the day it came out" do
    add_newsletter("open")
    sent = muse_says(right_answer)
    today = Date.today
    run("muse-ember-high", "--without-live", "--runs", "1")

    expect(sent.with do |request|
      _system, user = JSON.parse(request.body)["messages"]
      user["content"].first["text"].include?("Current date: 2027-05-18\nNewsletter date: 2027-05-18") &&
        user["content"].last["image_url"]["url"].start_with?("data:image/png")
    end).to have_been_made.once
    expect(Date.today).to eq(today)
  end

  it "sends the images that the app would, whatever their file names end in" do
    images = %w[jpeg JPG gif].to_h do |ending|
      add_newsletter("open", name: ending)
      copy = File.join(folder, "newsletters", ending)
      File.rename(File.join(copy, "images", "00.png"), File.join(copy, "images", "00.#{ending}"))
      page = File.join(copy, "page.html")
      File.write(page, File.read(page).gsub("00.png", "00.#{ending}"))
      [ending, SchoolBell::Evals::Newsletter.new(copy).request[:images].map { |image| image[:mime_type] }]
    end

    expect(images).to eq("jpeg" => ["image/jpeg"], "JPG" => ["image/jpeg"], "gif" => [])
  end

  it "fails a model on each hard rule and names the mistakes" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    live_says(right_answer)
    events = right_answer["events"]
    wrong_day = events.last.merge("start_date" => "2027-06-10")
    { events.first(3) => "Misses no more than the live model | No: 6 missed against 0",
      [*events.first(3), wrong_day] => "Gets no dates wrong | No: 6 wrong dates" }.each do |answer, line|
      muse_says(right_answer.merge("events" => answer))
      FileUtils.rm_rf(File.join(folder, "results", "answers", "muse-ember-high"))

      expect(run("muse-ember-high", "--all")).to eq(1)
      expect(report).to include(line, "Year 5 Camp")
    end
  end

  it "doesn't let better times make up for more misses" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    untimed = right_answer["events"].map { |one| one.merge("start_time" => nil) }
    live_says(right_answer.merge("events" => untimed))
    muse_says(right_answer.merge("events" => right_answer["events"].drop(1)))

    expect(run("muse-ember-high", "--all")).to eq(1)
    expect(report).to include("6 missed against 0")
  end

  it "fails a model that runs out of time, even when its second try works" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    live_says(right_answer)
    muse_says(right_answer)
    muse.to_timeout.then.to_return(reply(right_answer))

    expect(run("muse-ember-high", "--all")).to eq(1)
    expect(report).to include("Finishes every newsletter in time | No: 1 of 6",
                              "Misses no more than the live model | Yes")
  end

  it "counts every must-have event as missed when the live model fails a read" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    live.to_return(status: 500, body: "")
    muse_says(right_answer.merge("events" => right_answer["events"].drop(1)))

    expect(run("muse-ember-high", "--all")).to eq(0)
    expect(report).to include("| Misses no more than the live model | Yes |", "| Missed | 1.0 | 4.0 |")
  end

  it "names what a failed read missed, and leaves it out of the other averages" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    live_says(right_answer)
    failures = [{ status: 500, body: "" }] * 2
    muse.to_return(*failures, reply(right_answer))

    expect(run("muse-ember-high", "--all")).to eq(1)
    expect(report).to include("**Run 1 failed:**", "4 missed against 0", "| Events found | 4.0 | 4.0 |",
                              "* 2027-06-09 Year 5 Camp (1 of 3 runs)")
    expect(report).not_to include("Bake sale")
  end

  it "counts an answer the app can't use as a failed read" do
    add_newsletter("open")
    allow(SchoolBell::Extraction::Sanitizer).to receive(:new).and_raise(SchoolBell::Extraction::SanitizationError)
    muse_says(right_answer)
    run("muse-ember-high", "--without-live")

    expect(report).to include("**Run 1 failed:**", "| Missed | 4.0 |", "| Events found | – |")
  end

  it "gives no verdict without the held-back newsletters, three runs and the live model" do
    %w[open held_back].each { |kind| add_newsletter(kind) }
    live_says(right_answer)
    muse_says(right_answer)

    [[], ["--all", "--without-live"], ["--all", "--runs", "2"]].each do |options|
      expect(run("muse-ember-high", *options)).to eq(0)
      expect(report).to include("no verdict")
    end
    expect(run("old-model")).to eq(0)
    expect(report("old-model")).to include("nothing to be compared with")
  end

  it "keeps a failed answer until asked to try again, but never a refusal" do
    add_newsletter("open")
    options = ["muse-ember-high", "--without-live", "--runs", "1"]
    stub_request(:post, open_router).to_return(status: 401, body: "{}")
    expect { run(*options) }.to raise_error(described_class::Stop, /HTTP 401/)

    stub_request(:post, open_router).to_return(status: 200, body: { choices: [{ finish_reason: "length" }] }.to_json)
    run(*options)
    expect(report).to include("Run 1 failed:** OpenRouter answer was cut off")

    muse_says(right_answer)
    run(*options)
    expect(report).to include("cut off")
    expect(report).not_to include("run again by hand")
    run(*options, "--retry-failed")
    2.times do
      expect(report).to include("No mistakes.", "run again by hand")
      run(*options)
    end
  end

  it "stops before spending more than the limit, and keeps what it has" do
    add_newsletter("open")
    muse_says(right_answer, cost: 1.999)

    expect { run("muse-ember-high", "--without-live") }.to raise_error(described_class::Stop, /Stopped before/)
    expect(Dir[File.join(folder, "results", "answers", "**", "*.json")].size).to eq(1)
  end

  it "uses the made-up newsletters when there are no private ones, but never passes a model on them" do
    muse_says(right_answer)
    live_says(right_answer)

    expect(run("muse-ember-high", "--all")).to eq(0)
    expect(report).to include("no verdict", "made-up-term4-week9")
  end

  it "sends nothing unless told to" do
    ["n\n", ""].each do |answer|
      expect { run("muse-ember-high", answer: answer) }.to raise_error(described_class::Stop, "Nothing was sent.")
    end
    [0, -1].each do |runs|
      expect { run("muse-ember-high", "--runs", runs.to_s) }.to raise_error(described_class::Stop, /1 or more/)
    end
    # A blank key must not pick up the next line, which can be another secret.
    env.delete("OPENROUTER_API_KEY")
    File.write(File.join(folder, "none"), "OPENROUTER_API_KEY=\nSESSION_SECRET=other\n")
    expect { run("muse-ember-high") }.to raise_error(described_class::Stop, /OPENROUTER_API_KEY in \.env\.local/)
    expect { run("nope") }.to raise_error(described_class::Stop, /muse-ember-high/)
    expect { run }.to raise_error(described_class::Stop, /Usage/)
  end

  it "never runs in CI, and no workflow or spec starts it" do
    env["CI"] = "true"
    expect { run("muse-ember-high") }.to raise_error(described_class::Stop, /never run in CI/)

    root = described_class::ROOT
    _output, error, status = Open3.capture3({ "CI" => "true" }, "ruby", "evals/run.rb", "muse-ember-high", chdir: root)
    expect([status.success?, error]).to match([false, /never run in CI/])
    expect(Dir[File.join(root, ".github", "**", "*.yml")].map do |file|
      File.read(file)
    end.join).not_to include("evals/run")
    expect { Net::HTTP.get(URI("https://openrouter.ai/api/v1/models")) }
      .to raise_error(WebMock::NetConnectNotAllowedError)
    expect(File.readlines(File.join(root, ".dockerignore"), chomp: true)).to include("evals/")
  end

  it "loads nothing that can reach the database" do
    script = 'require "./evals/lib/command"; puts $LOADED_FEATURES.grep(/firestore|_store\.rb|container\.rb/)'
    loaded, = Open3.capture2("ruby", "-e", script, chdir: described_class::ROOT)

    expect(loaded).to eq("")
  end

  describe "the duplicate test" do
    let(:decisions) { "https://openrouter.ai/api/v1/decisions" }
    let(:pairs) { YAML.safe_load_file(SchoolBell::Evals::DuplicateTest::FILE) }

    # Answers every question the way each pair wants, or as `wrong` says.
    def scorer_says(wrong: {}, only: nil)
      (only ? calls_to(only, decisions) : stub_request(:post, decisions)).to_return do |request|
        body = JSON.parse(request.body)
        pair = pairs.find { |one| body["state"].include?(one["new"]["title"].to_json) }
        wanted = wrong.fetch(pair["name"], pair["wanted"])
        answers = body["questions"].to_h { |id, question| [id, answer_to(question, wanted)] }
        { status: 200, body: { answers: answers, usage: { cost: 0.00001 } }.to_json }
      end
    end

    def answer_to(question, wanted)
      return { type: "noul", noul: wanted == "drop" ? 0.01 : 0.99, confidence: 0.99 } if question["type"] == "noul"

      # The last choice is always "none of these".
      *, none = options = question["criteria"].keys
      choice = wanted == "same" ? options.first : none
      others = options.to_h { |option| [option, option == choice ? 0.99 : 0.01] }
      { type: "choice", choice: choice, probabilities: others, confidence: 0.99 }
    end

    it "asks the model about every pair" do
      scorer_says

      expect(run("d1.3", "--duplicates", "--without-live")).to eq(0)
      expect(output.string).to include("Not answered by the model: 0", "Wrongly merged: 0", "Duplicate missed: 0",
                                       "but wasn't compared")
      # What an event says is sent as its quote, so a pair can't use another name for it.
      quotes = pairs.flat_map { |pair| pair.values_at("new", "saved") }.compact.map { |event| event["source_quote"] }
      expect(quotes.compact.size).to be > 5
      quotes.compact.each do |quote|
        expect(a_request(:post, decisions).with { |sent| JSON.parse(sent.body)["state"].include?(quote) })
          .to have_been_made.at_least_once
      end
    end

    it "fails a model that merges two events, drops a real one or doesn't answer" do
      { "5pm Masses at two churches" => "same", "Christmas Day Mass" => "drop" }.each do |name, wrong|
        scorer_says(wrong: { name => wrong })
        expect(run("gemini-decision-2", "--duplicates", "--without-live")).to eq(1)
        expect(output.string).to include("1 (#{name})")
      end

      stub_request(:post, decisions).to_return(status: 500, body: "")
      expect(run("gemini-decision-2", "--duplicates", "--without-live")).to eq(1)
      expect(output.string).to include("Not answered by the model: #{pairs.size}")
    end

    it "doesn't let the app's own rules answer for the model" do
      stub_request(:post, decisions).to_return(status: 200, body: { answers: {} }.to_json)

      expect(run("gemini-decision-2", "--duplicates")).to eq(1)
      expect(output.string).to include("Not answered by the model: #{pairs.size}")
    end

    it "fails a model that misses more duplicates than the live one" do
      scorer_says
      expect(run("d1.3", "--duplicates")).to eq(0)
      expect(output.string).to include("d1.3 PASSES.")

      scorer_says(only: "liquid/d1.3", wrong: { "picture day is school photos" => "different" })
      expect(run("d1.3", "--duplicates")).to eq(1)
      expect(output.string).to include("1 duplicates missed against 0")
    end

    it "stops when the key is refused" do
      stub_request(:post, decisions).to_return(status: 402, body: "")
      expect { run("gemini-decision-2", "--duplicates", "--without-live") }
        .to raise_error(described_class::Stop, /was refused/)
    end

    it "stops when there is no connection" do
      stub_request(:post, decisions).to_raise(Faraday::ConnectionFailed.new("no route"))
      expect { run("d1.3", "--duplicates", "--without-live") }.to raise_error(described_class::Stop)
    end
  end
end
