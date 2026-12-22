# Helpers for the JSON API integration tests (test/controllers/api/v1/).
module ApiTestHelper
  # A new token's plaintext.
  def api_token(user = users(:marco), access: :write)
    ApiToken.issue!(user: user, name: "test", access: access).plaintext
  end

  # Sends a request to /api/v1: params become the query of a GET and the JSON
  # body of anything else. Without a token it uses a write token of marco's.
  def api(method, path, params: nil, token: nil, headers: {})
    @default_api_token ||= api_token unless token
    headers = { "Authorization" => "Bearer #{token || @default_api_token}", "Accept" => "application/json" }.merge(headers)

    unless method.to_sym == :get
      headers = { "Content-Type" => "application/json" }.merge(headers)
      params = params&.to_json
    end
    public_send(method, "/api/v1#{path}", params: params, headers: headers)
  end

  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]
end
