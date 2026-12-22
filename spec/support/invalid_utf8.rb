# frozen_string_literal: true

# Builds a string carrying invalid bytes for specs:
#   invalid_utf8("2026-10-21\xFF")
#   invalid_utf8("2026-10-21\xFF", encoding: Encoding::BINARY)
#   invalid_utf8("2026-10-21\xFF", freeze: true)
# The encoding/freeze params are mandatory knobs: BINARY-labelled and
# frozen inputs pin distinct hard-won invariants and must not silently
# collapse to plain UTF-8. Specs require this explicitly; spec_helper
# auto-loads only test_env.
def invalid_utf8(base, encoding: Encoding::UTF_8, freeze: false)
  value = base.dup.force_encoding(encoding)
  freeze ? value.freeze : value
end
