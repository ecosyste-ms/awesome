module ProjectsHelper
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
