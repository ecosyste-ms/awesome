module ReadmesHelper
  # Preserve embedded badges and line breaks until the final HTML allowlist.
  README_MARKDOWN = Commonmarker.new(
    options: {
      extension: { table: true, autolink: true, strikethrough: true, tasklist: true, header_ids: "" },
      render: { unsafe: true }
    },
    plugins: { syntax_highlighter: nil }
  )

  def project_readme(project)
    text = project.readme.byteslice(0, Project::README_MAX_BYTES).scrub
    filename = project.readme_file_name
    extension = File.extname(filename.to_s).downcase
    return tag.pre(text) unless extension.empty? || %w[.md .markdown .mdown .mkd .mkdn .mdn .mdtext].include?(extension)

    fragment = Nokogiri::HTML5.fragment(README_MARKDOWN.to_html(text))
    fragment.css('script, style, a.anchor[data-heading-content]').remove
    fragment.css('h1').each { |heading| heading.name = 'h2' }
    fragment.css('a[name]').each { |node| node['id'] ||= node['name'] }
    fragment.css('[id]').each { |node| node['id'] = "readme-#{node['id']}" }
    fragment.css('input').each do |input|
      input['type'] = 'checkbox'
      input['disabled'] = 'disabled'
    end
    readme_url = project.readme_url
    blob_root = project.blob_url('')
    fragment.css('a[href]').each { |link| resolve_readme_url(link, 'href', readme_url, blob_root) }
    raw_url = project.raw_url(filename)
    raw_root = project.raw_url('')
    fragment.css('img[src]').each do |image|
      resolve_readme_url(image, 'src', raw_url, raw_root)
      image['loading'] = 'lazy'
      image['referrerpolicy'] = 'no-referrer'
    end
    sanitize(fragment.to_html,
      tags: %w[h1 h2 h3 h4 h5 h6 p br hr a img strong b i em del s code pre blockquote ul ol li input
               table thead tbody tr th td details summary kbd sub sup dl dt dd],
      attributes: %w[id href src title alt loading referrerpolicy start colspan rowspan type checked disabled])
  rescue Commonmarker::NestingDepthExceededError, ArgumentError
    tag.pre(text)
  end

  def resolve_readme_url(node, attribute, base, root)
    value = node.remove_attribute(attribute).value
    return if value.blank?
    if attribute == 'href' && value.start_with?('#')
      node[attribute] = "#readme-#{value.delete_prefix('#')}"
      return
    end

    if value.start_with?('/') && !value.start_with?('//')
      base = root
      value = ".#{value}"
    end
    url = URI.parse(value)
    url = URI.join(base, value) if url.relative?
    node[attribute] = url.to_s if url.is_a?(URI::HTTP) || (attribute == 'href' && url.is_a?(URI::MailTo))
  rescue URI::Error
    nil
  end
end
