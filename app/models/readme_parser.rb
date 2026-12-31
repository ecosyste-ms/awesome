class ReadmeParser

  def self.load(url)
    conn = Faraday.new(url: url) do |faraday|
      faraday.response :follow_redirects
      faraday.adapter Faraday.default_adapter
    end

    response = conn.get
    return unless response.success?
    markdown = response.body
    new(markdown)
  end

  attr_reader :readme

  def initialize(readme)
    @readme = readme
  end

  def ignored_categories
    ['contents', 'table of contents', 'contributors', 'artwork and license', 'license', 'licenses', 'list of licenses']
  end

  def links(category, sub_category)
    @links ||= parse_links
    @links[category][sub_category]
  end

  def parse_links
    links = {}
    current_category = nil
    current_sub_category = nil
    ignored = false

    ListMarkdown::RENDERER.parse(readme).walk do |node|
      if node.type == :heading && node.header_level == 2
        current_category = plain_text(node)
        current_sub_category = nil
        ignored = ignored_categories.include?(current_category.downcase)
      elsif node.type == :heading && node.header_level == 3
        current_sub_category = plain_text(node)
      elsif !ignored
        entry = if node.type == :table_row && node.previous_sibling
          table_entry(node)
        elsif node.type == :paragraph && node.parent.type == :item && node.previous_sibling.nil?
          list_entry(node)
        end
        next unless entry

        category = current_category || 'Uncategorized'
        sub_category = current_category ? current_sub_category : 'Uncategorized'
        links[category] ||= {}
        links[category][sub_category] ||= []
        links[category][sub_category] << entry
      end
    end

    links
  end

  def project_links(self_urls: [])
    all_links = []

    parse_links.each do |category, sub_categories|
      sub_categories.each do |sub_category, links|
        links.each do |link|
          next unless link[:url].present?
          next unless link[:url].start_with?('http')
          next if self_link?(link[:url], self_urls)
          link[:category] = category
          link[:sub_category] = sub_category
          url_parts = link[:url].split('#').first.split('?', 2)
          url_parts[0] = url_parts[0].chomp('/')
          link[:url] = url_parts.join('?')
          all_links << link
        end
      end
    end

    all_links.uniq { |link| link[:url].downcase }
  end

  # Hosts whose bare root URL denotes a shared platform rather than a
  # project-specific page. A homepage pointing at one of these roots must not
  # exclude every project hosted on that platform.
  SHARED_PLATFORM_HOSTS = %w[github.com gitlab.com bitbucket.org codeberg.org sourceforge.net].freeze

  # Links into the project itself (anchors, contributing guides, its homepage)
  # are not independent projects, but URLs that merely share it as a prefix are.
  def self_link?(link_url, self_urls)
    link = comparable_url(link_url)
    Array(self_urls).any? do |self_url|
      own = comparable_url(self_url)
      next false if own.blank?

      host, path = own.split('/', 2)
      if SHARED_PLATFORM_HOSTS.include?(host) && (path.blank? || !path.include?('/'))
        next link == own
      end

      link == own || link.start_with?("#{own}/")
    end
  end

  def comparable_url(url)
    url.to_s.downcase.sub(/\Ahttps?:\/\//, '').split(/[?#]/, 2).first.to_s.chomp('/')
  end

  # README prose without code, HTML or URLs
  def text
    ListMarkdown::RENDERER.parse(readme).walk.filter_map { |node| node.string_content if node.type == :text }.join(' ').gsub(%r{https?://\S+}, ' ').squish
  end

  def entry_link(node)
    node.walk.find { |child| child.type == :link && child.walk.none? { |descendant| descendant.type == :image } && plain_text(child).present? }
  end

  def plain_text(node)
    node.walk.filter_map { |child| child.string_content if [:text, :code].include?(child.type) }.join.strip
  end

  def inline_markdown(nodes)
    nodes.map do |node|
      case node.type
      when :softbreak then "\n"
      when :linebreak then "\\\n"
      else ListMarkdown::RENDERER.to_commonmark(node).delete_suffix("\n")
      end
    end.join.strip
  end

  def list_entry(node)
    children = node.to_a
    index = children.index { |child| entry_link(child) }
    return unless index

    link = entry_link(children[index])
    description = inline_markdown(children.drop(index + 1)).sub(/\A[-–—:]\s+/, '')
    { name: plain_text(link), url: link.url, description: description.presence }
  end

  def table_entry(node)
    cells = node.to_a
    link = entry_link(cells.first)
    return unless link

    headers = node.parent.first_child.map { |cell| plain_text(cell).downcase }
    description_cell = cells[headers.index('description') || 1]
    description = inline_markdown(description_cell.to_a) if description_cell
    { name: plain_text(link), url: link.url, description: description.presence }
  end
end
