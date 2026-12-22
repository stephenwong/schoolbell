# frozen_string_literal: true

module DecideCaptureHelper
  def capture_decide(client, response)
    captured = {}
    expect(client).to receive(:decide).once do |**kwargs|
      captured.merge!(kwargs)
      response
    end
    captured
  end

  # Default-once stub (#123): converting an `allow` here would silently
  # weaken the call-count expectation, so the factory always uses
  # `expect(...).once` unless a spec needs a bespoke stub shape inline.
  def stub_decide(client, answers)
    expect(client).to receive(:decide).once.and_return(answers)
  end

  # Answer builders defaulting to the plain `score` shape (#123). Specs
  # pinning the legacy `noul` shape, numeric answers, or malformed
  # payloads keep those literals verbatim instead of using these.
  def score_answer(score)
    { "score" => score }
  end

  def choice_answer(choice, confidence)
    { "choice" => choice, "confidence" => confidence }
  end
end
