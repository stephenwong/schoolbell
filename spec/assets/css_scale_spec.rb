# frozen_string_literal: true

# Font sizes, spacing and corner radii come from the shared scale in base.css (BL-032).
RSpec.describe "Shared size scale" do
  scale = {
    "--text-2xs" => "0.65rem", "--text-xs" => "0.75rem", "--text-sm" => "0.8125rem", "--text-md" => "0.875rem",
    "--text-lg" => "1rem", "--text-xl" => "1.25rem", "--text-2xl" => "1.5rem",
    "--space-2" => "0.125rem", "--space-4" => "0.25rem", "--space-6" => "0.375rem", "--space-8" => "0.5rem",
    "--space-10" => "0.625rem", "--space-12" => "0.75rem", "--space-14" => "0.875rem", "--space-16" => "1rem",
    "--space-20" => "1.25rem", "--space-24" => "1.5rem", "--space-40" => "2.5rem", "--space-48" => "3rem",
    "--radius-xs" => "4px", "--radius-sm" => "7px", "--radius" => "10px", "--radius-pill" => "999px"
  }.freeze
  scale_name = /\A--(?:text-(?!muted\z).+|space-.+|radius(?:-.+)?)\z/ # --text-muted is a colour
  kinds = {
    /\Afont-size\z/ => "--text-",
    /\A(?:(?:grid-)?(?:row-|column-)?gap|(?:margin|padding)(?:-[a-z-]+)?)\z/ => "--space-",
    /\A(?:-[a-z]+-)?border(?:-[a-z]+)*-radius\z/ => "--radius"
  }.freeze
  # Too small for anything but the labels inside the 50 to 56px tiles.
  tile_labels = %w[.nl-tile-top .nl-tile-sub .date-month .date-weekday .routine-tile-time].freeze
  exceptions = [
    [".search-input", "font-size", "16px"], # iPhones zoom the page when a smaller field gets focus
    [".search-input", "padding", "var(--space-4) 2.1rem var(--space-4) var(--space-10)"], # room for the clear button
    ["body.is-merge-mode", "padding-bottom", "10rem"], # room for the fixed bar for selected events
    ["body.is-merge-mode", "padding-bottom", "17rem"], # and on a phone, where it is taller
    ["body.is-merge-mode", "padding-bottom", "24rem"], # and on the narrowest phones, where it is taller still
    [".sr-only", "margin", "-1px"] # standard way to hide text from view only
  ].freeze

  sheets = Dir[File.expand_path("../../public/css/*.css", __dir__)].to_h do |path|
    [File.basename(path), File.read(path)]
  end

  # Follows every brace, so sizes beside or inside a nested rule are read too.
  declarations = lambda do |css|
    open_rules = []
    found = []
    css.gsub(%r{/\*.*?\*/}m, "").scan(/([^{};]*)([{};]|\z)/) do |text, mark|
      text = text.strip.gsub(/\s+/, " ")
      next open_rules.push(text) if mark == "{"

      property, value = text.split(":", 2).map(&:strip)
      property = property.downcase unless property.nil? || property.start_with?("--")
      found << [open_rules.reject { |rule| rule.start_with?("@") }.last, property, value] if value
      raise "unmatched } in the CSS" if mark == "}" && open_rules.pop.nil?
    end
    raise "missing } after #{open_rules.last}" if open_rules.any?

    found
  end

  allowed = lambda do |selector, token, prefix|
    next true if %w[0 auto inherit].include?(token)
    next true if token == "50%" && prefix == "--radius"

    name = token[/\Avar\((--[\w-]+)\)\z/, 1]
    next false unless name&.start_with?(prefix) && scale.key?(name)

    name != "--text-2xs" || selector.split(/,\s*/).all? { |part| tile_labels.include?(part) }
  end

  problems = lambda do |css|
    declarations.call(css).flat_map do |selector, property, value|
      next ["#{selector} { #{property}: #{value} }"] if property == "font"
      next ["#{selector} { #{property}: missing semicolon }"] if value.gsub(/"[^"]*"|url\([^)]*\)/, "").include?(":")
      next [] if exceptions.include?([selector, property, value])

      prefix = kinds.find { |pattern, _| property.match?(pattern) }&.last
      next [] unless prefix

      value.split(/\s+/).reject { |token| allowed.call(selector, token, prefix) }
           .map { |token| "#{selector} { #{property}: #{token} }" }
    end
  end

  sheets.each do |name, css|
    it "takes every size in #{name} from the scale" do
      expect(problems.call(css)).to eq([])
    end
  end

  it "defines the scale once, in base.css" do
    defined = sheets.flat_map do |name, css|
      declarations.call(css).select { |_, property, _| property.match?(scale_name) }.map { |found| [name, *found] }
    end

    expect(defined).to match_array(scale.map { |variable, size| ["base.css", ":root", variable, size] })
  end

  {
    "a typed size" => ".x { padding: var(--space-4) 5px }",
    "a typed size inside a media query" => "@media (max-width: 9px) { .x { font-size: 0.83rem; } }",
    "a typed size inside calc()" => ".x { margin: calc(100% + 3px); }",
    "a fallback size" => ".x { gap: var(--space-4, 5px); }",
    "an undefined variable" => ".x { margin-top: var(--space-5); }",
    "the wrong kind of variable" => ".x { gap: var(--text-md); }",
    "a percentage that is not a radius" => ".x { padding: 50%; }",
    "the font shorthand" => ".x { font: 700 13px sans-serif; }",
    "a typed size before a nested rule" => ".x { padding: 5px; &:hover { color: red; } }",
    "a typed size after a nested rule" => ".x { &:hover { color: red; } padding: 5px; }",
    "a typed size before a nested media query" => ".x { font-size: 9px; @media (max-width: 9px) { color: red; } }",
    "a size hidden by a missing semicolon" => ".x { color: red\n padding: 5px; }",
    "an old property name" => ".x { grid-row-gap: 5px; }",
    "a browser-prefixed property" => ".x { -webkit-border-radius: 5px; }",
    "a property in capitals" => ".x { PADDING: 5px; }",
    "an exception used on the wrong side" => ".search-input { padding: 2.1rem; }",
    "tile-sized text elsewhere" => ".badge { font-size: var(--text-2xs); }"
  }.each do |mistake, css|
    it "catches #{mistake}" do
      expect(problems.call(css)).not_to be_empty
    end
  end

  it "refuses CSS with unmatched braces" do
    expect { problems.call(".x { padding: 5px; .y { color: red; }") }.to raise_error(/missing }/)
    expect { problems.call(".x { color: red; } }") }.to raise_error(/unmatched }/)
  end

  it "spots new scale steps whatever they are called, but not the text colour" do
    names = %w[--text-base --text-xxl --space-5 --radius-lg --text-muted --text]
    expect(names.grep(scale_name)).to eq(%w[--text-base --text-xxl --space-5 --radius-lg])
  end
end
