module Api
  module V1
    class DictionaryController < BaseController
      def index
        query = params[:q].to_s.squish
        render_data RemedyDictionary.search(query).map { |name| { name: name, exact: name.casecmp?(query) } }
      end
    end
  end
end
