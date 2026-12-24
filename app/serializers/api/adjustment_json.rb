module Api
  # Preload :user for lists.
  module AdjustmentJson
    module_function

    def call(adjustment)
      {
        id: adjustment.id,
        type: adjustment.adjustment_type,
        previous_granules: adjustment.previous_granules,
        new_granules: adjustment.new_granules,
        delta: adjustment.delta,
        reason: adjustment.reason,
        user: adjustment.user&.email,
        via: adjustment.via,
        created_at: adjustment.created_at&.iso8601
      }
    end
  end
end
