module Api
  module V1
    class MembersController < BaseController
      before_action :set_member, only: [ :show, :update, :destroy ]

      def index
        active = current_family.prescriptions.active.group(:family_member_id).count
        render_page(current_family.family_members.order(:name, :id)) do |member|
          MemberJson.call(member, active_prescriptions: active.fetch(member.id, 0))
        end
      end

      def show
        render_data MemberJson.call(@member)
      end

      def create
        member = current_family.family_members.create!(member_params)
        render_data MemberJson.call(member), status: :created
      end

      def update
        @member.update!(member_params)
        render_data MemberJson.call(@member)
      end

      def destroy
        @member.destroy!
        render_data({ deleted: true })
      end

      private

      def set_member
        @member = current_family.family_members.find(params[:id])
      end

      def member_params
        params.permit(:name)
      end
    end
  end
end
