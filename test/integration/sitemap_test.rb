require 'test_helper'

class SitemapTest < ActionDispatch::IntegrationTest
  test 'sitemap includes directories, public lists and topics on the canonical host' do
    create(:list, url: 'https://github.com/Org/Awesome-Ruby', projects_count: 40,
      repository: { 'description' => 'Ruby tools' })
    create(:list, projects_count: 2)
    create(:list, url: 'https://gitlab.com/org/awesome-tools', projects_count: 40)
    # Repository metadata can change before the displayable flag is refreshed.
    template = create(:list, projects_count: 40)
    template.update_column(:repository, { 'template' => true })
    derived = create(:list, projects_count: 40)
    derived.update_column(:repository, { 'template_full_name' => 'org/template' })
    create(:project)
    Topic.create!(name: 'Ruby', slug: 'ruby')
    Topic.create!(name: 'Missing slug', slug: '')

    get sitemap_path
    assert_response :success
    assert_equal 'application/xml', response.media_type
    doc = Nokogiri::XML(response.body, &:strict)
    urls = doc.xpath('//sm:url/sm:loc', sm: 'http://www.sitemaps.org/schemas/sitemap/0.9').map(&:text)
    assert_equal %w[/ /projects /topics /lists/org/awesome-ruby /topics/ruby].map { |path| "https://awesome.ecosyste.ms#{path}" }.sort, urls.sort

    get sitemap_path, headers: { 'If-None-Match' => response.etag }
    assert_response :not_modified
  end

  test 'requests reuse cached XML until it expires' do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    get sitemap_path
    assert_response :success
    original = response.body

    list = create(:list, projects_count: 40)
    get sitemap_path
    assert_response :success
    assert_equal original, response.body

    travel 13.hours do
      get sitemap_path
      assert_response :success
      assert_includes response.body, list_path(list)
    end
  end
end
