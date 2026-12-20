require 'test_helper'

class PageMetadataTest < ActionDispatch::IntegrationTest
  setup do
    @list = create(:list, url: 'https://github.com/markets/awesome-ruby', projects_count: 50,
      repository: { 'description' => 'Ruby libraries', 'topics' => ['ruby'] })
    @topic = Topic.create!(slug: 'ruby', name: 'Ruby', github_count: 150, short_description: 'Ruby language')
    @project = create(:project, url: 'https://github.com/Example/Tool', last_synced_at: Time.current,
      keywords: %w[ruby example-tool], readme: "# Tool\n\nA library", repository: {
        'description' => 'Useful Ruby code', 'language' => 'Ruby', 'icon_url' => 'https://example.org/icon.png'
      })
    create(:list_project, project: @project, list: @list)
  end

  test 'the lists directory has one preferred URL and links to the other directories' do
    [root_path, lists_path(page: 1, per_page: 100, utm_source: 'news')].each do |path|
      get path
      assert_canonical '/'
      assert_select 'h1', count: 1
      assert_select 'nav a[href=?]', projects_path
      assert_select 'nav a[href=?]', topics_path
      assert_select 'article a[href=?]', topic_path(@topic)
    end
    get lists_path(topic: 'ruby')
    assert_canonical '/lists?topic=ruby'
    get projects_path(language: 'Ruby', utm_source: 'news')
    assert_canonical '/projects?language=Ruby'
  end

  test 'case-insensitive list filters share a canonical URL' do
    %w[Ruby RUBY ruby].each do |language|
      get list_path(@list, language: language)
      assert_canonical list_path(@list, language: 'ruby')
    end
  end

  test 'array filters are ignored by both the project results and metadata' do
    get projects_path(keyword: ['unrelated'], language: ['Go'], owner: ['unknown'])
    assert_canonical projects_path
    assert_select 'article a[href=?]', project_path(@project)
  end

  test 'project summaries feature the three most starred lists with stable ties' do
    @list.update!(stars: 1)
    { 'first' => 20, 'second' => 20, 'popular' => 50 }.each do |name, stars|
      list = create(:list, url: "https://github.com/example/#{name}", projects_count: 50,
        repository: { 'description' => 'Ruby tools', 'stargazers_count' => stars })
      create(:list_project, project: @project, list: list)
    end
    get project_path(@project)
    assert_select 'meta[name=description][content=?]', 'Useful Ruby code. Featured in popular, first, and second.'
  end

  test 'detail pages use stored slugs, descriptions and public list names' do
    get '/projects/github.com/example/tool?source=other'
    assert_canonical project_path(@project)
    assert_select 'h1', count: 1
    assert_select 'meta[property="og:image"][content=?]', @project.avatar_url
    assert_select 'meta[name=description][content=?]', 'Useful Ruby code. Featured in awesome-ruby.'
    assert_select 'aside a[href=?]', topic_path(@topic)
    assert_select 'aside a[href=?]', projects_path(keyword: 'example-tool')

    get '/topics/Ruby'
    assert_canonical topic_path(@topic)
    assert_select 'title', text: /Ruby Projects and Awesome Lists/
    assert_select 'meta[name=description][content=?]', 'Ruby language'
    assert_select 'a[href="#"]', count: 0
  end

  test 'exclude searches, sort variants, combined filters, empty results and unsynced projects' do
    [lists_path(query: 'Ruby'), topics_path(query: 'Ruby'), projects_path(sort: 'stars'),
     projects_path(per_page: 10), suggestions_topics_path,
     projects_path(language: 'Ruby', keyword: 'ruby'), list_path(@list, language: 'Ruby', topic: 'ruby'),
     list_path(@list, category: 'Missing'), project_path(create(:project))].each do |path|
      get path
      assert_response :success
      assert_select 'meta[name=robots][content=noindex]'
      assert_select 'link[rel=canonical]', count: 0
    end
  end

  test 'HTML directories reject out-of-range pagination' do
    [lists_path, projects_path, topics_path, topic_path(@topic), suggestions_topics_path].each do |path|
      get path, params: { page: 999 }
      assert_response :not_found
    end
  end

  def assert_canonical(path)
    assert_response :success
    assert_select 'link[rel=canonical][href=?]', "https://awesome.ecosyste.ms#{path}"
    assert_select 'meta[name=robots]', count: 0
  end
end
