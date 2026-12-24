class Current < ActiveSupport::CurrentAttributes
  attribute :family
  # The name of the API token behind this request, nil for a person or a job.
  attribute :via
end
