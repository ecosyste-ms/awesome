class Sitemap
  include Rails.application.routes.url_helpers

  def to_xml
    file = SitemapGenerator::Builder::SitemapFile.new(
      host: 'https://awesome.ecosyste.ms/', adapter: self, compress: false
    )
    each_path { |path| file.add(path, lastmod: nil, priority: nil, changefreq: nil) }
    file.write
    @xml
  end

  def each_path
    yield root_path
    yield projects_path
    yield topics_path

    List.displayable.where('url ILIKE ?', 'https://github.com/%/%').select(:id, :url).find_each do |list|
      yield list_path(list)
    end
    Topic.where.not(slug: [nil, '']).select(:id, :slug).find_each do |topic|
      yield topic_path(topic)
    end
  end

  # Capture sitemap_generator output without writing to the web process's filesystem.
  def write(_location, xml)
    @xml = xml
  end
end
