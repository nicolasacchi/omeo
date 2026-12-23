class ScanItemsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_scan_item

  def update
    was_unclear = @scan_item.unclear?

    @scan_item.scan_session.while_reviewable! { @scan_item.correct!(changes) }
    # 205 asks the inline editor to reload: the badge and the button counts changed.
    head @scan_item.unclear? == was_unclear ? :ok : :reset_content
  rescue ScanSession::NotReviewable
    head :conflict
  end

  # Completes an unclear tube that a confirmed scan left out, which adds it to
  # the inventory.
  def identify
    return redirect_to_changed_scan unless @scan_item.scan_session.confirmed?

    remedy = @scan_item.identify!(identifying_changes)
    scan = @scan_item.scan_session.reload
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(@scan_item, partial: "scan_sessions/added_tube", locals: { item: @scan_item, remedy: remedy }),
          confirmed_summary(scan)
        ]
      end
      format.html { redirect_to scan_session_path(scan), notice: t("flash.scan_items.added", name: remedy.display_name) }
    end
  rescue ActiveRecord::RecordInvalid
    # The form comes back with what was typed.
    @scan_item.assign_attributes(identifying_params)
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace(@scan_item, partial: "scan_sessions/unclear_tube", locals: { item: @scan_item }),
          status: :unprocessable_entity
      end
      format.html do
        @scan_session = @scan_item.scan_session
        @unclear_tubes = @scan_session.unclear_items.sort_by(&:id).map { |item| item == @scan_item ? @scan_item : item }
        flash.now[:alert] = t("flash.scan_items.incomplete")
        render "scan_sessions/show", status: :unprocessable_entity
      end
    end
  rescue ScanSession::NotReviewable, ScanItem::NotUnclear
    redirect_to_changed_scan
  end

  # Takes a tube out of the scan, so that a confirm leaves it out without
  # forcing the user to cancel (and lose) the whole scan.
  def destroy
    @scan_item.remove!
    scan = @scan_item.scan_session.reload

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: scan.confirmed? ? [ turbo_stream.remove(@scan_item), confirmed_summary(scan) ] : skipped(scan)
      end
      format.html { redirect_to scan_session_path(scan), notice: t("flash.scan_items.removed") }
    end
  rescue ScanSession::NotReviewable
    redirect_to_changed_scan
  end

  private

  # A scan item is only reachable through a scan of the current family.
  def set_scan_item
    @scan_item = ScanItem.joins(:scan_session)
      .where(scan_sessions: { family_id: current_family.id })
      .find(params[:id])
  end

  # The page was open while somebody else confirmed the scan or read the tube.
  def redirect_to_changed_scan
    redirect_to scan_session_path(@scan_item.scan_session_id), alert: t("flash.scan_items.changed_meanwhile")
  end

  def confirmed_summary(scan)
    turbo_stream.replace("confirmed_summary", partial: "scan_sessions/confirmed_summary", locals: { scan: scan })
  end

  # Only the row goes: replacing the others would lose edits that weren't saved.
  def skipped(scan)
    if scan.scan_items.none?
      return turbo_stream.replace("scan_review", partial: "scan_sessions/empty_review", locals: { scan: scan })
    end

    renumbered = scan.numbered_items.select { |item, _number| item.id > @scan_item.id }
    [
      turbo_stream.remove(@scan_item),
      turbo_stream.replace("review_actions", partial: "scan_sessions/review_actions",
        locals: { scan: scan, known_count: scan.known_items.size }),
      *renumbered.map { |item, number| turbo_stream.update(helpers.dom_id(item, :number), number.to_s) }
    ]
  end

  # The inline editor sends the whole row on every edit, as text.
  def changes
    changed = scan_item_params.to_h.reject { |field, value| value.to_s == @scan_item[field].to_s }
    if (granules = changed["estimated_granules"])
      changed["estimated_granules"] = Integer(granules, exception: false) || granules.presence
    end
    # A corrected name settles the doubt about it; missing values still keep the tube unclear.
    changed["unclear"] = false if changed.key?("remedy_name")
    changed
  end

  # The form sends every field. A partly readable name that was left alone only
  # counts as given once the form has asked about it.
  def identifying_changes
    changes = identifying_params.to_h
    changes.delete("remedy_name") if changes["remedy_name"] == @scan_item.remedy_name && params[:name_checked].blank?
    changes
  end

  def identifying_params
    params.require(:scan_item).permit(:remedy_name, :potency, :scale, :brand)
  end

  def scan_item_params
    params.require(:scan_item).permit(:remedy_name, :potency, :scale, :brand, :estimated_granules, :tube_type, :unclear)
  end
end
