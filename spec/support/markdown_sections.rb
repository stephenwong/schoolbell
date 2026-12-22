# frozen_string_literal: true

# Shared markdown-section extraction for the docs specs. Callers pass
# explicit `heading:` and `stop:` values because their stop semantics
# intentionally differ: ADR sections stop at the next "## " heading,
# while a backlog detail's §7 stops only at "## 8." (or EOF). String
# headings/stops are regexp-escaped; Regexp values use their source
# verbatim. With `include_heading: true` the whole match (heading line
# included) is returned via `.to_s`, mirroring the backlog spec's
# original `content[/^## 7\..+?(?=^## 8\.|\z)/m].to_s`; otherwise the
# stripped body is returned, or "" when the heading is missing,
# mirroring the ADR spec's original `section_body` fallback.
module MarkdownSections
  def markdown_section(content, heading:, stop:, include_heading: false)
    heading_pattern = heading.is_a?(Regexp) ? heading.source : Regexp.escape(heading)
    stop_pattern = stop.is_a?(Regexp) ? stop.source : Regexp.escape(stop)

    if include_heading
      content.match(/^#{heading_pattern}.+?(?=^#{stop_pattern}|\z)/m)&.[](0).to_s
    else
      match = content.match(/^#{heading_pattern}\s*\n+(.+?)(?=\n#{stop_pattern}|\z)/m)
      match ? match[1].strip : ""
    end
  end
end
