module Vision
  # Raised by adapters when the vision API call fails in a way that may succeed
  # on retry (timeout, connection failure, 429 rate-limit, 5xx). ProcessScanJob
  # retries on this; an empty result array now unambiguously means "the model
  # genuinely found nothing", never "the call failed".
  class TransientError < StandardError; end
end
