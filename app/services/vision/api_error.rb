module Vision
  # Raised by adapters on a non-retryable API failure (auth error, malformed
  # request, other 4xx). ProcessScanJob lets this propagate to its terminal
  # rescue, which marks the scan failed and notifies the user — rather than
  # masquerading as a successful-but-empty scan.
  class ApiError < StandardError; end
end
