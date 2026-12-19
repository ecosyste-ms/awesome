class ApplicationController < ActionController::Base
  skip_forgery_protection
  before_action { request.session_options[:skip] = true }
  include Pagy::Backend

  before_action :set_cache_headers

  def default_url_options(options = {})
    Rails.env.production? ? { :protocol => "https" }.merge(options) : options
  end

  def sanitize_sort(allowed_columns, default: 'updated_at')
    sort_param = params[:sort].presence || default
    sql = allowed_columns[sort_param] || allowed_columns[default] || default
    Arel.sql(sql)
  end

  def pagy_get_page(vars, force_integer: true)
    page = super
    raise ActionController::BadRequest, 'Page exceeds the maximum of 10000' if page.to_i > 10_000

    page
  end

  # Routing drops a trailing slash from the slug, and Bingbot requests
  # links containing %2F as %252F, so the slug arrives still encoded.
  def find_by_requested_slug(model)
    slug = params[:id]
    raise ActiveRecord::RecordNotFound if slug.include?("\0")

    record = model.find_by_slug("#{slug}/") if request.original_fullpath.split('?').first.end_with?('/')
    record ||= model.find_by_slug(slug)
    return record if record
    raise ActiveRecord::RecordNotFound unless slug.match?(/%2F/i)

    @encoded_slug = true
    model.find_by_slug!(slug.gsub(/%2F/i, '/'))
  end

  def redirect_to_slug(record)
    redirect_to polymorphic_path(record, params: request.query_parameters), status: :moved_permanently
  end

  def set_cache_headers
    return unless request.get? || request.head?
    expires_in 5.minutes, public: true, stale_while_revalidate: 1.hour
    response.headers['CDN-Cache-Control'] = "max-age=#{4.hours.to_i}, stale-while-revalidate=#{1.day.to_i}"
  end
end
