module Api
  module V1
    class DictionaryController < BaseController
      LIMIT = 10

      def index
        query = params[:q].to_s.squish
        canonical = RemedyDictionary.exact(query)
        names = [ canonical, *RemedyDictionary.search(query, limit: LIMIT) ].compact.uniq.first(LIMIT)
        render_data names.map { |name| { name: name, exact: name == canonical } }
      end
    end
  end
end
