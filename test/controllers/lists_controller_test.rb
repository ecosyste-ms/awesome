require 'test_helper'

class ListsControllerTest < ActionDispatch::IntegrationTest

  setup do
    @list = create(:list,
      projects_count: 50,
      repository: {
        'fork' => false,
        'archived' => false,
        'description' => 'Test list',
        'topics' => ['test']
      }
    )
  end

  test 'renders index' do
    get '/'
    assert_response :success
    assert_template 'lists/index'
    assert_select 'h2', text: /\A\s*Awesome Lists\s*\z/
  end

  test 'searches share keyword counts and refresh them after expiry' do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    get lists_path, params: { query: 'Test list' }
    assert_select 'a.list-group-item', text: /test/

    @list.update!(repository: { 'description' => 'Test list', 'topics' => ['ruby'] })
    get lists_path, params: { query: 'other' }
    assert_select 'a.list-group-item', text: /test/

    travel 61.minutes do
      get lists_path, params: { topic: 'ruby' }
      assert_select 'a.list-group-item.active', text: /ruby/
      assert_select 'a.list-group-item', text: /test/, count: 0
    end
  end

  test 'index heading includes filters without a total count' do
    @list.update!(primary_language: 'Ruby')

    get lists_path, params: { topic: 'test', language: 'Ruby', query: 'Test list' }

    assert_response :success
    assert_select 'h2', text: /\A\s*"test"\s+"Ruby"\s+"Test list"\s+Awesome Lists\s*\z/
  end

  test 'renders show' do
    get list_url(@list)
    assert_response :success
    assert_template 'lists/show'
  end

  test 'renders show with list projects' do
    list = create(:list,
      displayable: true,
      projects_count: 50,
      repository: {
        'description' => 'Test list description',
        'stargazers_count' => 500
      }
    )
    project = create(:project,
      last_synced_at: 1.hour.ago,
      repository: { 'name' => 'test-project' }
    )
    list_project = create(:list_project,
      list: list,
      project: project,
      name: 'Test Project',
      description: 'A test project',
      category: 'Testing'
    )

    get list_url(list)
    assert_response :success
    assert_includes response.body, 'Test list description'
    assert_includes response.body, 'Test Project'
    assert_includes response.body, 'Testing'
  end

  test 'renders show with page param' do
    create_list(:list_project, 3, list: @list)

    get list_url(@list, page: 2)
    assert_response :success
    assert_template 'lists/show'
  end

  test 'renders 404 for non-displayable list' do
    list = create(:list, projects_count: 10)
    list.update_column(:displayable, false)

    get list_url(list)
    assert_response :not_found
  end

  test 'renders displayable list successfully' do
    list = create(:list,
      projects_count: 50,
      repository: {
        'fork' => false,
        'archived' => false,
        'description' => 'A valid list description',
        'topics' => ['ruby']
      }
    )

    get list_url(list)
    assert_response :success
  end

  test 'renders markdown' do
    get '/lists/markdown'
    assert_response :success
    assert_template 'lists/markdown'
  end

  test 'markdown generates correct TOC anchors for languages with special characters' do
    List.delete_all

    create(:list, primary_language: 'C', list_of_lists: false, displayable: true, projects_count: 50, stars: 300,
           repository: { 'fork' => false, 'archived' => false, 'description' => 'C list' })
    create(:list, primary_language: 'C#', list_of_lists: false, displayable: true, projects_count: 50, stars: 200,
           repository: { 'fork' => false, 'archived' => false, 'description' => 'C# list' })
    create(:list, primary_language: 'C++', list_of_lists: false, displayable: true, projects_count: 50, stars: 100,
           repository: { 'fork' => false, 'archived' => false, 'description' => 'C++ list' })

    get '/lists/markdown'
    assert_response :success

    assert_includes response.body, '[C Lists](#c-lists)'
    assert_includes response.body, '[C# Lists](#c-lists-1)'
    assert_includes response.body, '[C++ Lists](#c-lists-2)'
  end

  test 'renders rss' do
    # Make additional lists for RSS content - ensure it's the newest by setting created_at
    list1 = create(:list,
      url: 'https://github.com/awesome/test-rss-list',
      description: 'RSS Test Description',
      displayable: true,
      projects_count: 30,
      repository: { 'fork' => false, 'archived' => false },
      created_at: 1.second.from_now
    )

    get '/lists.rss'

    # Assert response success and correct template
    assert_response :success
    assert_equal 'application/rss+xml; charset=utf-8', @response.content_type
    assert_template 'lists/index'

    # Validate RSS feed content - use the full slug rather than just the ID
    assert_includes @response.body, 'test-rss-list'
    # assert_includes @response.body, list1.description

    # Validate structure of RSS feed
    assert_includes @response.body, '<rss version="2.0">'
    assert_includes @response.body, '<channel>'
    assert_includes @response.body, '<item>'
    assert_includes @response.body, '<title>test-rss-list</title>'
  end

  test 'returns not modified for an unchanged rss feed' do
    get '/lists.rss'
    assert_response :success
    etag = response.headers['ETag']
    last_modified = response.headers['Last-Modified']

    get '/lists.rss', headers: { 'If-None-Match' => etag }
    assert_response :not_modified

    get '/lists.rss', headers: { 'If-Modified-Since' => last_modified }
    assert_response :not_modified

    create(:list, url: 'https://github.com/awesome/newer-list', projects_count: 30,
      repository: { 'fork' => false, 'archived' => false })
    get '/lists.rss', headers: { 'If-None-Match' => etag }
    assert_response :success
    assert_includes response.body, '<title>newer-list</title>'
  end

  test 'handles null byte in query parameter' do
    get '/', params: { query: "test\x00query" }
    assert_response :success
  end

  test 'handles null byte in sort parameter' do
    get '/', params: { sort: "stars\x00" }
    assert_response :success
  end

  test 'handles null byte in order parameter' do
    get '/', params: { order: "asc\x00" }
    assert_response :success
  end

  test 'handles null byte in topic parameter' do
    get '/', params: { topic: "ruby\x00" }
    assert_response :success
  end

  test 'handles null byte in language parameter' do
    get '/', params: { language: "ruby\x00" }
    assert_response :success
  end

  test 'list links leave slashes unencoded' do
    assert_equal "/lists/#{@list.slug}", list_path(@list)
    assert_includes list_path(@list), 'lists/lists/'
  end

  test 'redirects a double encoded slug to the list and keeps filters' do
    get "/lists/#{@list.slug.gsub('/', '%252F')}?topic=test"
    assert_response :moved_permanently
    assert_redirected_to "/lists/#{@list.slug}?topic=test"
  end

  test 'returns 404 for a double encoded slug when the list is not displayable' do
    @list.update_columns(displayable: false)

    get "/lists/#{@list.slug.gsub('/', '%252F')}"
    assert_response :not_found
  end

  test 'returns 404 for a null byte in the slug' do
    get '/lists/nobody/missing%00'
    assert_response :not_found
  end

  test 'returns 404 for an unknown list' do
    get '/lists/nobody/missing'
    assert_response :not_found
  end
end
