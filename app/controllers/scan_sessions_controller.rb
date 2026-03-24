class ScanSessionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def new
    @scan_session = ScanSession.new
  end

  def create
    @scan_session = current_family.scan_sessions.build(
      user: current_user,
      source: :web,
      status: :processing
    )
    @scan_session.image.attach(params[:image])

    if @scan_session.save
      ProcessScanJob.perform_later(@scan_session.id)
      redirect_to scan_session_path(@scan_session), notice: "Processing your scan..."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @scan_session = current_family.scan_sessions.find(params[:id])
    @scan_items = @scan_session.scan_items.order(:id)
  end

  def confirm
    @scan_session = current_family.scan_sessions.find(params[:id])
    merger = InventoryMerger.new(current_family)
    merger.merge_scan_items(@scan_session.scan_items)
    @scan_session.confirmed!
    redirect_to remedies_path, notice: "#{@scan_session.scan_items.count} remedies added to inventory."
  end

  def cancel
    @scan_session = current_family.scan_sessions.find(params[:id])
    @scan_session.cancelled!
    redirect_to remedies_path, notice: "Scan cancelled."
  end
end
