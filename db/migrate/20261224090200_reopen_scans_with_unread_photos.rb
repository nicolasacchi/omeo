# A failed scan used to keep a photo that could not be read automatically, and
# offered another try. Now a photo waits until somebody reads it, and "failed"
# means that it never arrived.
class ReopenScansWithUnreadPhotos < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE scan_sessions SET status = 1 -- pending_review
      WHERE status IN (0, 4) -- processing, failed
        AND id IN (SELECT record_id FROM active_storage_attachments WHERE record_type = 'ScanSession' AND name = 'image')
    SQL
  end

  def down
  end
end
