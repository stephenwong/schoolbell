# frozen_string_literal: true

module DecideCaptureHelper
  def capture_decide(client, response)
    captured = {}
    expect(client).to receive(:decide).once do |**kwargs|
      captured[:input] = kwargs[:input] if kwargs.key?(:input)
      captured[:questions] = kwargs[:questions] if kwargs.key?(:questions)
      captured[:deadline] = kwargs[:deadline] if kwargs.key?(:deadline)
      response
    end
    captured
  end
end
