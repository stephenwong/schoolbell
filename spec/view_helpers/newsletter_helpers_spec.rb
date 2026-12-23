# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

# The helpers only pass calls on. What each one returns is covered in the
# presenter specs.
RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"

  presenters = [
    described_class::NewsletterPresenter, described_class::NewsletterLinkingPresenter,
    described_class::NoticeRoutinePresenter
  ]
  passed_on = [described_class::NewsletterHelpers, described_class::NoticeRoutineHelpers].flat_map do |helpers|
    helpers.instance_methods(false).filter_map do |name|
      presenter = presenters.find { |candidate| candidate.respond_to?(name) }
      [helpers.instance_method(name), presenter] if presenter
    end
  end

  it "covers every helper except the three that rename the call" do
    all = [described_class::NewsletterHelpers, described_class::NoticeRoutineHelpers]
          .flat_map { |helpers| helpers.instance_methods(false) }

    expect(all - passed_on.map { |method, _presenter| method.name })
      .to contain_exactly(:event_icon_for, :event_search_text, :routine_search_text)
  end

  passed_on.each do |method, presenter|
    it "passes ##{method.name} to #{presenter.name.split("::").last} with every argument" do
      positional = method.parameters.filter_map { |type, name| name if %i[req opt].include?(type) }
      keywords = method.parameters.filter_map { |type, name| [name, :"#{name}_value"] if %i[key keyreq].include?(type) }
      allow(presenter).to receive(method.name).and_return(:result)

      expect(helper.public_send(method.name, *positional, **keywords.to_h)).to eq(:result)
      expect(presenter).to have_received(method.name).with(*positional, **keywords.to_h)
    end
  end
end
