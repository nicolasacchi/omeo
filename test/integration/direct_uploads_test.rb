require "test_helper"

class DirectUploadsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  test "nobody can upload a file outside the app's own forms" do
    blob = { filename: "x.bin", byte_size: 4, checksum: Digest::MD5.base64digest("test"), content_type: "application/octet-stream" }

    assert_no_difference -> { ActiveStorage::Blob.count } do
      post "/rails/active_storage/direct_uploads", params: { blob: blob }, as: :json
      assert_response :not_found

      sign_in users(:marco)
      post "/rails/active_storage/direct_uploads", params: { blob: blob }, as: :json
      assert_response :not_found
    end
  end
end
