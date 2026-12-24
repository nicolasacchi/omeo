# Remembers which API token wrote a record, so the family can tell an agent's
# work from its own. The name as it was: tokens get revoked and deleted.
module RecordedVia
  extend ActiveSupport::Concern

  included do
    before_create { self.via ||= Current.via }
  end
end
