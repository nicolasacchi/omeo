module Api
  module V1
    # JSON API for external agents and the `remedium` CLI. Every answer is
    # { data:, meta: } or { error: { code:, message:, details: } }; codes are
    # stable, messages are English.
    class BaseController < ActionController::API
      include Pagy::Method

      RATE_LIMIT_PER_MINUTE = 120
      DEFAULT_PER_PAGE = 50
      MAX_PER_PAGE = 200
      # Keeps the offset inside SQLite's integer range.
      MAX_PAGE = 1_000_000

      before_action :authenticate_token!
      before_action :require_family!
      before_action :require_write_access!, unless: -> { request.get? || request.head? }
      before_action :enforce_rate_limit!
      include ApiIdempotency

      rescue_from ActiveRecord::RecordNotFound do |error|
        render_error :not_found, "not_found", "#{error.model || "Record"} not found."
      end
      rescue_from ActiveRecord::RecordInvalid do |error|
        render_validation_errors(error.record)
      end
      rescue_from ActiveRecord::RecordNotUnique do
        render_error :conflict, "already_exists", "A record with the same identity already exists."
      end
      rescue_from ActionController::ParameterMissing do |error|
        render_error :bad_request, "parameter_missing", error.message
      end
      rescue_from ActionDispatch::Http::Parameters::ParseError do
        render_error :bad_request, "invalid_json", "The request body is not valid JSON."
      end
      rescue_from Prescription::NotActive do
        render_error :conflict, "prescription_not_active", "The prescription is completed or cancelled."
      end

      private

      attr_reader :current_token

      def current_user = current_token.user
      def current_family = Current.family

      def authenticate_token!
        plaintext = request.authorization.to_s[/\ABearer (.+)\z/, 1]
        @current_token = ApiToken.authenticate(plaintext)
        return render_error(:unauthorized, "unauthorized", "Missing or invalid API token.") unless current_token

        current_token.touch_usage!
        Current.family = current_user.family
        Current.via = current_token.name
      end

      def require_family!
        render_error :forbidden, "no_family", "The token's user does not belong to a family yet." unless current_family
      end

      def require_write_access!
        return if current_token.write_access?

        render_error :forbidden, "read_only_token", "This token can only read."
      end

      def enforce_rate_limit!
        render_rate_limited if rate_limited?("api_rate:#{current_token.id}", RATE_LIMIT_PER_MINUTE)
      end

      def rate_limited?(key, limit, within: 1.minute)
        count = with_cache { |cache| cache.increment(key, 1, expires_in: within, initial: 0) }
        count.present? && count > limit
      end

      # Throttling and replays are safeguards: a cache outage must not take the
      # API down with it. Returns nil when the cache fails.
      def with_cache
        yield Rails.cache
      rescue StandardError => error
        Rails.logger.error("API cache unavailable: #{error.class}: #{error.message}")
        nil
      end

      def render_rate_limited(message = "Too many requests. Retry in a minute.", retry_after: 1.minute)
        response.headers["Retry-After"] = retry_after.to_i.to_s
        render_error :too_many_requests, "rate_limited", message
      end

      def family_json
        current_family.slice(:id, :name, :low_stock_threshold_percent)
      end

      def render_data(data, status: :ok, meta: nil)
        render json: { data: data, meta: meta }.compact, status: status
      end

      # Paginates with ?page= and ?per_page=, serializing each record with the block.
      def render_page(scope, &serializer)
        per_page = params.fetch(:per_page, DEFAULT_PER_PAGE).to_s.to_i.clamp(1, MAX_PER_PAGE)
        page = params[:page].to_s.to_i.clamp(1, MAX_PAGE)
        pagy, records = pagy(scope, limit: per_page, page: page)
        render_data records.map(&serializer),
          meta: { page: pagy.page, per_page: per_page, pages: pagy.pages, total: pagy.count }
      end

      def render_error(status, code, message, details: nil)
        render json: { error: { code: code, message: message, details: details }.compact }, status: status
      end

      def render_validation_errors(record)
        render_error :unprocessable_entity, "validation_failed", record.errors.full_messages.to_sentence,
          details: record.errors.to_hash
      end

      # A value outside an enum or format is the caller's mistake, not a crash.
      def render_invalid(field, message)
        render_error :unprocessable_entity, "validation_failed", "#{field} #{message}", details: { field => [ message ] }
      end
    end
  end
end
