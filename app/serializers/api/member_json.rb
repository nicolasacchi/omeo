module Api
  module MemberJson
    module_function

    # Lists pass the count of active prescriptions, grouped in one query.
    def call(member, active_prescriptions: member.prescriptions.active.count)
      {
        id: member.id,
        name: member.name,
        active_prescriptions: active_prescriptions,
        created_at: member.created_at.iso8601
      }
    end

    def brief(member)
      member && { id: member.id, name: member.name }
    end
  end
end
