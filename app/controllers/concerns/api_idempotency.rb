# Lets a client repeat a POST safely. Agents retry after a timeout without
# knowing whether the first attempt went through, and here a repeated POST adds
# stock or prescribes twice. A request sent again with the same Idempotency-Key
# gets the stored answer of the first one.
module ApiIdempotency
  extend ActiveSupport::Concern

  REPLAY_WINDOW = 24.hours
  # How long an unfinished attempt blocks its key if the process dies.
  PENDING_WINDOW = 5.minutes

  included do
    around_action :replay_idempotent_request, if: -> { request.post? && idempotency_key }
  end

  private

  def idempotency_key
    request.headers["Idempotency-Key"].presence
  end

  def replay_idempotent_request
    cache_key = "api_idempotency:#{current_token.id}:#{Digest::SHA256.hexdigest("#{request.path}\n#{idempotency_key}")}"
    fingerprint = idempotency_fingerprint

    claimed = with_cache { |cache| cache.write(cache_key, { fingerprint: fingerprint }, unless_exist: true, expires_in: PENDING_WINDOW) }
    # No stored entry despite a refused claim means the cache is unavailable:
    # serve the request rather than block it.
    if !claimed && (previous = with_cache { |cache| cache.read(cache_key) })
      return replay(previous, fingerprint)
    end

    begin
      yield
    rescue StandardError
      with_cache { |cache| cache.delete(cache_key) }
      raise
    end

    if response.successful?
      answer = { fingerprint: fingerprint, status: response.status, body: response.body }
      with_cache { |cache| cache.write(cache_key, answer, expires_in: REPLAY_WINDOW) }
    else
      with_cache { |cache| cache.delete(cache_key) }
    end
  end

  def replay(previous, fingerprint)
    if previous[:fingerprint] != fingerprint
      render_error :unprocessable_entity, "idempotency_key_reused", "This Idempotency-Key was already used with a different request body."
    elsif previous[:status].nil?
      render_error :conflict, "request_in_progress", "The first request with this Idempotency-Key is still running. Retry shortly."
    else
      response.headers["Idempotency-Replayed"] = "true"
      render json: previous[:body], status: previous[:status]
    end
  end

  # Photos are identified by size: hashing them would mean reading them twice.
  def idempotency_fingerprint
    content = request.form_data? ? request.content_length.to_s : request.raw_post
    Digest::SHA256.hexdigest(content)
  end
end
