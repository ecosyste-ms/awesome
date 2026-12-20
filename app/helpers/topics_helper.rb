module TopicsHelper
  def keyword_path(keyword, fallback)
    @keyword_topics ||= begin
      keywords = if @projects
        @projects.flat_map { |project| project.keywords.first(5) }
      elsif @project
        @project.keywords
      else
        @lists.flat_map { |list| list.topics.first(10) }
      end
      Topic.where(slug: keywords.compact.map(&:downcase).uniq).pluck(:slug).to_set
    end
    slug = keyword.downcase
    @keyword_topics.include?(slug) && @topic&.slug != slug ? topic_path(slug) : fallback
  end

  def related_topic_links(topic)
    @local_topics ||= begin
      slugs = (@topics || [topic]).flat_map(&:related_topics).compact.map(&:downcase).uniq
      Topic.where(slug: slugs).pluck(:slug).to_set
    end
    safe_join(topic.related_topics.map do |name|
      slug = name.downcase
      destination = @local_topics.include?(slug) ? topic_path(slug) : "https://github.com/topics/#{ERB::Util.url_encode(slug)}"
      link_to name, destination, class: 'badge rounded-pill bg-light link-dark text-decoration-none'
    end, ' ')
  end
end
