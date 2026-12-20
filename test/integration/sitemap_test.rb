require 'test_helper'

class SitemapTest < ActionDispatch::IntegrationTest
  test 'sitemap includes directories, public lists and topics on the canonical host' do
    create(:list, url: 'https://github.com/Org/Awesome-Ruby', projects_count: 40,
      repository: { 'description' => 'Ruby tools' })
    create(:list, projects_count: 2)
    create(:project)
    Topic.create!(name: 'Ruby', slug: 'ruby')

    get sitemap_path
    assert_response :success
    assert_equal 'application/xml', response.media_type
    doc = Nokogiri::XML(response.body, &:strict)
    urls = doc.xpath('//sm:url/sm:loc', sm: 'http://www.sitemaps.org/schemas/sitemap/0.9').map(&:text)
    assert_equal %w[/ /projects /topics /lists/org/awesome-ruby /topics/ruby].map { |path| "https://awesome.ecosyste.ms#{path}" }.sort, urls.sort

    get sitemap_path, headers: { 'If-None-Match' => response.etag }
    assert_response :not_modified
  end
end
