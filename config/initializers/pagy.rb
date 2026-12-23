# Default page size of the HTML lists. Without :client_limit, pagy never reads a
# limit from the request.
Pagy::OPTIONS[:limit] = 24

Pagy::OPTIONS.freeze
