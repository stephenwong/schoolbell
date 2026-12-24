# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../support/repo_file_helpers"

# Runs the two "did only docs change?" scripts from the workflows on a small Git
# repository, with a stand-in for the GitHub command line.
RSpec.describe "Skipping a deploy when only docs changed" do
  include RepoFileHelpers

  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  before do
    # Git sets these for hooks and `rebase --exec`. They would send the commits below to that repository.
    %w[GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE].each { |name| ENV.delete(name) }
    git("init", "--quiet", "--initial-branch=main")
    git("config", "user.name", "Test")
    git("config", "user.email", "test@example.com")
    git("remote", "add", "origin", @dir)
  end

  def git(*)
    output, status = Open3.capture2e("git", *, chdir: @dir)
    raise output unless status.success?

    output.strip
  end

  def commit(files)
    files.each do |path, text|
      full_path = File.join(@dir, path)
      FileUtils.mkdir_p(File.dirname(full_path))
      text ? File.write(full_path, text) : FileUtils.rm(full_path)
    end
    git("add", "--all")
    git("commit", "--quiet", "--allow-empty", "--message", "change")
    git("rev-parse", "HEAD")
  end

  def script(workflow, job, step_id)
    steps = YAML.safe_load(read_repo_file(".github/workflows/#{workflow}")).dig("jobs", job, "steps")
    steps.find { |step| step["id"] == step_id }.fetch("run")
  end

  def run_script(text, sha:, github: "exit 1")
    bin = File.join(@dir, ".git", "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), "#!/bin/sh\n#{github}\n", perm: 0o755)
    output = File.join(@dir, ".git", "output")
    FileUtils.rm_f(output)
    env = { "PATH" => "#{bin}:#{ENV.fetch("PATH")}", "GITHUB_OUTPUT" => output, "GITHUB_SHA" => sha,
            "GITHUB_REPOSITORY" => "example/app" }
    log, status = Open3.capture2e(env, "bash", "-e", "-c", text, chdir: @dir)
    raise log unless status.success?

    File.read(output)
  end

  def docs_only(sha, last_success:)
    run_script(script("ci-cd.yml", "changes", "docs"), sha: sha, github: "echo #{last_success}")
  end

  it "skips when only docs, workflows or lint settings changed since the last successful push" do
    released = commit("lib/app.rb" => "1", "README.md" => "1")
    docs = commit("README.md" => "2", "docs/guide.md" => "1", ".github/workflows/ci-cd.yml" => "1",
                  ".rubocop.yml" => "1", ".editorconfig" => "1")

    expect(docs_only(docs, last_success: released)).to eq("docs_only=true\n")
  end

  it "deploys code left behind by a failed push, even if the next push changes only docs" do
    released = commit("lib/app.rb" => "1")
    commit("lib/app.rb" => "2")
    docs = commit("README.md" => "1")

    expect(docs_only(docs, last_success: released)).to eq("docs_only=false\n")
  end

  it "deploys an empty commit, which restarts the app, even if the docs push before it hasn't succeeded" do
    released = commit("lib/app.rb" => "1")
    commit("README.md" => "1")
    restart = commit({})

    expect(docs_only(restart, last_success: released)).to eq("docs_only=false\n")
  end

  it "deploys an empty commit that was then merged with a docs change made elsewhere" do
    released = commit("lib/app.rb" => "1")
    git("checkout", "--quiet", "-b", "elsewhere")
    commit("README.md" => "1")
    git("checkout", "--quiet", "main")
    commit({})
    git("merge", "--quiet", "--no-edit", "elsewhere")

    expect(docs_only(git("rev-parse", "HEAD"), last_success: released)).to eq("docs_only=false\n")
  end

  it "deploys when a failed push's code is taken out again, because that code may be live" do
    released = commit("lib/app.rb" => "1")
    commit("lib/app.rb" => "broken")
    commit("README.md" => "1")
    undone = commit("lib/app.rb" => "1")

    expect(docs_only(undone, last_success: released)).to eq("docs_only=false\n")
  end

  it "deploys when history was rewritten since the last successful push" do
    base = commit("lib/app.rb" => "1")
    released = commit("lib/app.rb" => "2")
    git("branch", "elsewhere")
    git("reset", "--quiet", "--hard", base)
    docs = commit("README.md" => "1")

    expect(docs_only(docs, last_success: released)).to eq("docs_only=false\n")
  end

  # The first push's run gave way to the second, so it succeeded without deploying.
  it "deploys when a push undoes a failed one that an undeployed push had given way to" do
    commit("lib/a.rb" => "1", "lib/b.rb" => "1")
    gave_way = commit("lib/a.rb" => "2")
    commit("lib/b.rb" => "2")
    undone = commit("lib/b.rb" => "1", "README.md" => "1")

    expect(docs_only(undone, last_success: gave_way)).to eq("docs_only=false\n")
  end

  it "deploys when an app file was moved into docs" do
    released = commit("lib/old_rules.rb" => "the same text\n" * 20)
    moved = commit("lib/old_rules.rb" => nil, "docs/old_rules.rb" => "the same text\n" * 20)

    expect(docs_only(moved, last_success: released)).to eq("docs_only=false\n")
  end

  it "deploys when there is no earlier success, or GitHub can't say" do
    docs = commit("README.md" => "1")

    expect(docs_only(docs, last_success: "")).to eq("docs_only=false\n")
    expect(docs_only(docs, last_success: "0" * 40)).to eq("docs_only=false\n")
    expect(run_script(script("ci-cd.yml", "changes", "docs"), sha: docs)).to eq("docs_only=false\n")
  end

  def still_deploys?(sha)
    guard = script("deploy-terraform.yml", "terraform-apply", "tip-guard").gsub("${{ github.sha }}", sha)
    run_script(guard, sha: sha)
  end

  it "never treats a change to the app as docs, in either script" do
    paths = %w[app.rb Dockerfile Gemfile config/puma.rb data/terms.yml lib/app.rb public/js/app.js terraform/iam.tf
               views/layout.erb]
    head = commit("README.md" => "1")

    results = paths.to_h do |path|
      released = head
      changed = head = commit(path => "changed")
      [path, [docs_only(changed, last_success: released), still_deploys?(released)]]
    end

    expect(results).to eq(paths.to_h { |path| [path, %W[docs_only=false\n proceed=false\n]] })
  end

  describe "a deploy that is no longer the newest push" do
    it "goes ahead if only docs came after it" do
      code = commit("lib/app.rb" => "1")
      commit("README.md" => "1", "docs/guide.md" => "1", ".github/workflows/ci-cd.yml" => "1",
             ".rubocop.yml" => "1", ".editorconfig" => "1")

      expect(still_deploys?(code)).to eq("proceed=true\n")
    end

    it "goes ahead if the docs changes after it cancel each other out" do
      code = commit("lib/app.rb" => "1", "README.md" => "1")
      commit("README.md" => "2")
      commit("README.md" => "1")

      expect(still_deploys?(code)).to eq("proceed=true\n")
    end

    it "gives way to newer code, including a file moved into docs" do
      code = commit("lib/app.rb" => "1", "lib/old_rules.rb" => "the same text\n" * 20)
      commit("lib/old_rules.rb" => nil, "docs/old_rules.rb" => "the same text\n" * 20)

      expect(still_deploys?(code)).to eq("proceed=false\n")
    end
  end
end
