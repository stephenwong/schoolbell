# frozen_string_literal: true

module SchoolBell
  module Security
    module HostPattern
      HOST_REGEX = /\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\z/
    end
  end
end
