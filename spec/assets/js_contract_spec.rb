# frozen_string_literal: true

# A rule about what is never written, which no browser example can prove (ADR-025).
RSpec.describe "Script contracts" do
  it "never builds page content from HTML strings" do
    scripts = Dir[File.expand_path("../../public/js/*.js", __dir__)].reject { |path| path.end_with?(".min.js") }
    expect(scripts.select { |path| File.read(path).include?("innerHTML") }).to eq([])
  end
end
