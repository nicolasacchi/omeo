module Api
  module V1
    # Plain language through the app's own LLM, for callers without a model.
    class AskController < BaseController
      FLOW = "api_chat"

      def create
        text = params[:text]
        return render_invalid(:text, "must be a string") unless text.nil? || text.is_a?(String)
        return render_invalid(:text, "can't be blank") if text.blank?

        max = Telegram::AiRouter::MAX_MESSAGE_LENGTH
        return render_invalid(:text, "is too long (maximum is #{max} characters)") if text.length > max

        router = Telegram::AiRouter.new(current_user, nil, notifier: collector, flow: FLOW)
        router.process(text)
        # The router answers a crash with an apology; here it must be an error.
        raise router.error if router.error

        case router.failure
        when :rate_limited
          render_rate_limited
        when :llm_unavailable
          render_error :service_unavailable, "llm_unavailable", "No LLM provider answered. Retry later or use the data endpoints."
        else
          render_data({ replies: collector.replies, action: router.last_action, model: router.model })
        end
      end

      def choice
        handled = Telegram::Callbacks.new(current_user, nil, notifier: collector, flow: FLOW)
          .handle(params.require(:choice).to_s)
        return render_error(:not_found, "not_found", "Unknown choice.") unless handled

        render_data({ replies: collector.replies })
      end

      private

      def collector
        @collector ||= ReplyCollector.new
      end
    end
  end
end
