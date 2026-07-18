class MakeUserRefsNullable < ActiveRecord::Migration[8.1]
  # Account deletion must not destroy shared family history: prescriptions and
  # inventory adjustments survive their creator (user_id goes NULL).
  def change
    change_column_null :prescriptions, :user_id, true
    change_column_null :inventory_adjustments, :user_id, true
  end
end
