# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../evals/lib/setup"

RSpec.describe SchoolBell::Evals::Setup do
  # Otherwise new models would be compared with one that the app no longer uses.
  it "marks the live app's own models and settings as live" do
    tfvars = File.read(File.expand_path("../../terraform/prod.tfvars", __dir__))
    { "readers" => "extraction_model", "scorers" => "decision_model" }.each do |job, setting|
      expect(described_class.live(job).model).to eq(tfvars[/^#{setting}\s*=\s*"([^"]+)"/, 1])
    end

    arguments = { api_key: "k", model: "meta/muse-ember-1.1", quota_breaker: nil }
    live = described_class.live("readers").client(api_key: "k", limit: nil, tries: nil)
    app = SchoolBell::Extraction::OpenRouterClient.new(**arguments)
    %i[@model @settings @prompt].each do |setting|
      expect(live.instance_variable_get(setting)).to eq(app.instance_variable_get(setting))
    end
  end
end
