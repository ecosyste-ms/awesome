module ListsHelper
  def list_icon(list, size:, loading: 'lazy')
    url = list.repository&.dig('icon_url')
    if url.to_s.start_with?('https://')
      image_tag url, size: "#{size}x#{size}", alt: '', loading: loading, class: 'rounded-3'
    else
      bootstrap_icon 'collection', width: size, height: size, class: 'text-primary bg-light rounded-3 p-2'
    end
  end

  def list_description(description)
    html = ListMarkdown::RENDERER.to_html(description)
    sanitize(html, tags: %w[a code em strong del br], attributes: %w[href title])
  rescue Commonmarker::NestingDepthExceededError
    h(description)
  end

  def list_filter_path(changes)
    list_path(@list, @filters.merge(changes).compact.symbolize_keys.merge(anchor: 'list-entries'))
  end
end
