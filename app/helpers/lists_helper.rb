module ListsHelper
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
