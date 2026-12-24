# frozen_string_literal: true

# How long the block kept the processor busy, in seconds. Unlike the clock on
# the wall, this doesn't grow while other programs slow the machine down.
def processor_seconds
  started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  yield
  Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started
end
