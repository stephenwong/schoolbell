# frozen_string_literal: true

# Shared Schoolzine fixture reader. The path resolves from this file's own
# directory so consumers keep their local let names. Memoization is
# per-example (the cache lives on the example-group instance), matching the
# lifetime of the lets it replaces; reads are non-mutating. Specs require
# this explicitly; spec_helper auto-loads only test_env.
module SchoolzineFixture
  def schoolzine_fixture_path
    File.expand_path("../fixtures/schoolzine_sample.html", __dir__)
  end

  def read_schoolzine_fixture
    @read_schoolzine_fixture ||= File.read(schoolzine_fixture_path)
  end
end
