class SitemapsController < ApplicationController
  def show
    xml = Rails.cache.fetch('sitemap.xml', expires_in: 12.hours, race_condition_ttl: 1.minute) do
      Sitemap.new.to_xml
    end

    render xml: xml if stale?(etag: xml, public: true)
  end
end
