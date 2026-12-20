module ProjectsHelper
  def project_summary(project)
    return project.description unless project.last_synced_at && project.repository.present?

    names = project.lists.displayable.order_by_stars.order(:id).select(:url).limit(3).map(&:name)
    return project.description if names.empty?

    description = project.description.to_s.strip
    description += '.' if description.present? && !description.end_with?('.', '!', '?')
    [description, "Featured in #{names.to_sentence}."].compact_blank.join(' ')
  end

  def project_title(project)
    project.repository&.dig('full_name').presence || project.slug
  end

  def project_date(value)
    date = Date.iso8601(value)
    tag.time(date.strftime('%-d %b %Y'), datetime: date.iso8601)
  rescue Date::Error
    value
  end
end
