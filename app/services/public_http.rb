class PublicHttp
  REDIRECT_STATUSES = [301, 302, 303, 307, 308].freeze
  MAX_REDIRECTS = 5
  MAX_BODY_BYTES = 10.megabytes

  class ResponseTooLarge < SsrfFilter::Error; end

  Response = Data.define(:status, :body, :url) do
    def success?
      (200..299).cover?(status)
    end
  end

  def self.get(url, allowed_hosts: nil, read_body: true)
    uri = URI.parse(url.to_s)

    (MAX_REDIRECTS + 1).times do |redirects|
      unless uri.is_a?(URI::HTTP) && uri.hostname.present? && uri.userinfo.nil?
        raise SsrfFilter::Error, 'An HTTP(S) URL without credentials is required'
      end
      if allowed_hosts && !allowed_hosts.include?(uri.hostname.downcase)
        raise SsrfFilter::Error, 'Host is not allowed'
      end

      response = body = nil
      # Leaving the block early closes the connection before Net::HTTP reads the body.
      returned = catch(:headers_only) do
        SsrfFilter.get(uri.to_s,
          max_redirects: 0, allow_unfollowed_redirects: true,
          headers: { 'User-Agent' => 'awesome.ecosyste.ms' },
          http_options: { open_timeout: 10, read_timeout: 30 }) do |streamed|
          response = streamed
          throw :headers_only unless read_body && !redirect?(streamed)
          body = limited_body(streamed)
        end
      end
      response ||= returned
      status = response.code.to_i
      unless redirect?(response)
        return Response.new(status, body || (response.body if read_body), uri.to_s)
      end

      raise SsrfFilter::TooManyRedirects, 'Too many redirects' if redirects == MAX_REDIRECTS
      uri = URI.join(uri.to_s, response['location'])
    end
  end

  def self.redirect?(response)
    REDIRECT_STATUSES.include?(response.code.to_i) && response['location'].present?
  end

  def self.limited_body(response)
    body = nil
    response.read_body do |chunk|
      (body ||= String.new(encoding: chunk.encoding)) << chunk
      raise ResponseTooLarge, "Response is larger than #{MAX_BODY_BYTES} bytes" if body.bytesize > MAX_BODY_BYTES
    end
    body || ''
  end
end
