# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"
require_relative "../../lib/dedup/dedup_policy"

# Facts that runbooks repeat from the code, where a wrong one leads somebody
# to the wrong action.
RSpec.describe "Runbooks that repeat facts from the code" do
  include RepoFileHelpers

  it "lists the duplicate limits in use" do
    runbook = read_repo_file("docs/runbooks/ai-extraction.md")
    limits = runbook.scan(/^\| `(\w+_THRESHOLD)` \| ([\d.]+) \|/).to_h

    expect(limits.keys).to contain_exactly("AUTO_MERGE_THRESHOLD", "POSSIBLE_DUP_THRESHOLD",
                                           "DROP_RELEVANCE_THRESHOLD", "REVIEW_RELEVANCE_THRESHOLD")
    limits.each { |name, value| expect(value.to_f).to eq(SchoolBell::Dedup::DedupPolicy.const_get(name)), name }
  end

  # A demo card forgets a field that isn't in this list at the first press.
  it "says that a new field must join the ones a demo card remembers" do
    demo_step = read_repo_file("docs/runbooks/ai-extraction.md")[%r{^\| \d+ \| `lib/routes/demo/.*}]

    expect(demo_step).to include("lib/routes/demo/page_state.rb", "`CARRIED_FIELDS`")
    expect(read_repo_file("lib/routes/demo/page_state.rb")).to include("CARRIED_FIELDS = ")
  end

  # Events only come from a scan: the app has no form for adding one.
  it "sends people to Google Calendar to add an event themselves" do
    advice = read_repo_file("docs/runbooks/production-problems.md").scan(/(?<!no way to )\badd [^.|]*\bevents?\b[^.|]*/)

    expect(advice).not_to be_empty
    expect(advice).to all(include("straight to Google Calendar"))
  end

  # Every push deploys its own copy, so a version set by hand is ignored.
  it "undoes a deploy only by reverting the commit" do
    runbook = read_repo_file("docs/runbooks/breaking-data-change.md")

    expect(runbook).to include("production-problems.md#undo-a-deploy")
    expect(runbook).not_to match(/image\s+SHA\s+via\s+Terraform/)
    expect(read_repo_file("terraform/prod.tfvars")).not_to include("image_tag")
  end

  # An alert on an event that is never logged stays silent.
  it "asks for alerts only on events the app logs" do
    adr = read_repo_file("docs/adr/007-autonomous-scanner-defense-hardening.md")
    events = adr[/Configure Cloud Monitoring log-based alerts for .*/].to_s.scan(/`(\w+)`/).flatten
    code = Dir.glob(File.expand_path("../../lib/**/*.rb", __dir__)).map { |path| File.read(path) }.join("\n")

    expect(events).to include("quota_exceeded")
    expect(events.reject { |event| code.include?(%("#{event}")) }).to eq([])
  end

  # A renamed field that Firestore filters on hides old records from the app.
  it "names every field that Firestore filters on" do
    runbook = read_repo_file("docs/runbooks/breaking-data-change.md")
    stores = Dir.glob(File.expand_path("../../lib/store/**/*.rb", __dir__)).map { |path| File.read(path) }.join("\n")
    queried = stores.scan(/\.where\(:(\w+)/).flatten.uniq
    listed = runbook[/\*\*Queried server-side\*\*.*?(?=\n  - )/m].to_s.scan(/`(?:notices|routines|newsletters)\.(\w+)/)

    expect(queried).not_to be_empty
    expect(listed.flatten.uniq).to match_array(queried)
  end

  # A renamed field that these still call by its old name loses a parent's edits.
  it "names the stored fields that hold the names of other fields" do
    runbook = read_repo_file("docs/runbooks/breaking-data-change.md")

    expect(runbook[/\*\*Normalize-only fields\*\*.*?(?=\n\n)/m])
      .to include("`edited_fields`", "`detail_dates`", "`overruled`")
  end

  # The REST client can't do this, and a plain list leaves out merged notices.
  it "tells people to change stored records only in ways that work" do
    runbook = read_repo_file("docs/runbooks/breaking-data-change.md")

    expect(runbook).not_to include("FieldValue")
    expect(runbook).not_to include("batch.update")
    expect(runbook).to include("include_merged: true")
  end

  # Terraform doesn't use gcloud's own sign-in, so without this it can't open its state.
  it "signs Terraform in before any guide opens the state file" do
    guides = %w[terraform/README.md docs/runbooks/production-problems.md].map { |path| read_repo_file(path) }.join("\n")
    commands = guides.scan(/^```bash\n(.*?)^```/m).flatten.grep(/terraform init(?! -backend=false)/)

    expect(commands.size).to eq(3)
    expect(commands).to all(match(/gcloud auth application-default login.*terraform init/m))
  end
end
