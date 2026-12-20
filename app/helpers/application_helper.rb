module ApplicationHelper
  include Pagy::Frontend

  def page_metadata(path, title:, description:, filters: {}, image: nil, noindex: false)
    page = @pagy&.page
    @meta_title = [title, *filters.values, ("Page #{page}" if page && page > 1)].compact_blank.join(' · ')
    @meta_description = description
    @meta_image = image if image.to_s.start_with?('https://')

    return if noindex || filters.size > 1
    return if @pagy && @pagy.limit != (@list ? 200 : Pagy::DEFAULT[:limit])

    filters = filters.transform_values(&:downcase) if @list
    query = filters.to_h.merge(page: page && page > 1 ? page : nil).compact.to_query
    @canonical_url = Rails.configuration.x.public_url + path
    @canonical_url += "?#{query}" if query.present?
  end

  def meta_title
    [@meta_title, 'Ecosyste.ms: Awesome'].compact_blank.join(' | ')
  end

  def meta_description
    (@meta_description.presence || app_description).squish.truncate(180, separator: ' ')
  end

  def app_name
    "Awesome"
  end

  def app_description
    'An open API service indexing awesome lists of open source software.'
  end

  def obfusticate_email(email)
    return unless email
    email.split('@').map do |part|
      # part.gsub(/./, '*') 
      part.tap { |p| p[1...-1] = "****" }
    end.join('@')
  end

  def distance_of_time_in_words_if_present(time)
    return 'N/A' unless time
    distance_of_time_in_words(time)
  end

  def rounded_number_with_delimiter(number)
    return 0 unless number
    number_with_delimiter(number.round(2))
  end

  def bootstrap_icon(symbol, options = {})
    return "" if symbol.nil?
    icon = BootstrapIcons::BootstrapIcon.new(symbol, options)
    content_tag(:svg, icon.path.html_safe, icon.options)
  end

  def http_link_to(url, label = url)
    uri = URI.parse(url.to_s)
    return h(url) unless uri.is_a?(URI::HTTP) && uri.hostname.present? && uri.userinfo.nil?

    link_to label, url
  rescue URI::InvalidURIError
    h(url)
  end
end
