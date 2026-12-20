module TopicsHelper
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
