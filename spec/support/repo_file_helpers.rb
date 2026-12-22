# frozen_string_literal: true

# Shared repo-file readers for the infra specs. Memoization is per-example
# (the cache lives on the example-group instance), so a mutated file during
# an example cannot leak into the next one. Specs require this explicitly;
# spec_helper auto-loads only test_env.
module RepoFileHelpers
  WORKFLOW_PATHS = %w[
    .github/workflows/ci-cd.yml
    .github/workflows/publish-image.yml
    .github/workflows/deploy-terraform.yml
  ].freeze

  def read_repo_file(path)
    repo_file_cache[path] ||= File.read(File.expand_path("../../#{path}", __dir__))
  end

  def workflow_texts
    WORKFLOW_PATHS.map { |path| read_repo_file(path) }
  end

  def job_section(text:, job:)
    section = text[/^  #{Regexp.escape(job)}:\n(.*?)(?=^  \S|\z)/m, 1]
    raise ArgumentError, "job_section: no job #{job.inspect} in workflow text" unless section

    section
  end

  def step_slice(text, from:, to: nil)
    from_at = text.index(from)
    raise ArgumentError, "step_slice: missing step #{from.inspect} in workflow text" unless from_at
    return text[from_at..] unless to

    to_at = text.index(to, from_at)
    raise ArgumentError, "step_slice: missing step #{to.inspect} after #{from.inspect} in workflow text" unless to_at

    text[from_at...to_at]
  end

  private

  def repo_file_cache
    @repo_file_cache ||= {}
  end
end
