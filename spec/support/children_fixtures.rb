# frozen_string_literal: true

# Shared children fixtures (#163). TEST_CHILDREN is the canonical
# Mia/Year 3, Jack/Year 5, Sam/Kindergarten set; callers use slices for
# subsets (e.g. TEST_CHILDREN[0, 2]) and .map(&:dup) at save call sites so
# the frozen hashes are never handed to a store directly. The Mia/Year 2
# fixtures in the settings and routines specs are a different fixture and
# intentionally stay literal. Specs require this explicitly and only
# test-env is auto-loaded by spec_helper.
TEST_CHILDREN = [
  { name: "Mia", year_group: "Year 3" },
  { name: "Jack", year_group: "Year 5" },
  { name: "Sam", year_group: "Kindergarten" }
].map(&:freeze).freeze

module ChildrenFixtures
  def string_keyed_children(children = TEST_CHILDREN)
    children.map { |child| { "name" => child[:name], "year_group" => child[:year_group] } }
  end
end
