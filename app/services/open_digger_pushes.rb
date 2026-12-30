require 'net/http'
require 'zlib'

class OpenDiggerPushes
  def self.each(hour)
    return enum_for(__method__, hour) unless block_given?

    uri = URI("https://gharchive.open-digger.net/#{hour.to_date}-#{hour.hour}.json.gz")
    Net::HTTP.start(uri.host, uri.port, use_ssl: true, max_retries: 0) do |http|
      http.request(Net::HTTP::Get.new(uri, 'Accept-Encoding' => 'identity')) do |response|
        response.value
        raise "Unexpected archive status #{response.code}" unless response.is_a?(Net::HTTPOK)

        inflate(response.enum_for(:read_body)) do |event|
          next unless event['type'] == 'PushEvent'

          name = event.dig('repo', 'name')
          ref = event.dig('payload', 'ref')
          next unless name.present? && ref&.start_with?('refs/heads/') && event['created_at']

          yield name.downcase, ref.delete_prefix('refs/heads/'), Time.iso8601(event['created_at'])
        end
      end
    end
  end

  def self.inflate(chunks)
    gzip = Zlib::Inflate.new(Zlib::MAX_WBITS + 16)
    line = ''.b
    chunks.each do |chunk|
      gzip.inflate(chunk) do |data|
        data.each_line do |part|
          line << part
          next unless line.end_with?("\n")

          yield JSON.parse(line)
          line.clear
        end
      end
    end
    gzip.finish
    yield JSON.parse(line) unless line.empty?
  ensure
    gzip&.close
  end
end
