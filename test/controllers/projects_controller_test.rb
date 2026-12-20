require 'test_helper'

class ProjectsControllerTest < ActionDispatch::IntegrationTest
  test "only highlight a sort matching the effective project order" do
    create(:project, last_synced_at: 1.hour.ago, repository: { 'name' => 'tool' })
    get projects_path
    assert_select 'nav[aria-label="Sort projects"] a.active', text: 'Most stars'
    get projects_path(order: 'desc')
    assert_select 'nav[aria-label="Sort projects"] a.active', count: 0
    get projects_path(sort: 'last_synced_at', order: 'desc')
    assert_select 'nav[aria-label="Sort projects"] a.active', text: 'Recently synced'
  end

  test "sorting keeps project filters and uses sync time instead of edit time" do
    repository = { 'owner' => 'rails', 'language' => 'Ruby', 'stargazers_count' => 1234 }
    recent = create(:project, repository: repository, keywords: %w[web], last_synced_at: 1.hour.ago)
    popular = create(:project, repository: repository.merge('stargazers_count' => 5000),
      keywords: %w[web], last_synced_at: 2.days.ago)
    filters = { owner: 'rails', language: 'Ruby', keyword: 'web' }

    get projects_path(filters)
    assert_equal [popular, recent], assigns(:projects)
    assert_select "#project_#{recent.id}", text: /1,234 stars/
    sort = css_select('nav a').find { |a| a.text == 'Recently synced' }
    assert_equal projects_path(**filters, sort: 'last_synced_at', order: 'desc'), sort['href']
    get sort['href']
    assert_equal [recent, popular], assigns(:projects)
  end

  test "project shows public list context and linked keywords with sparse repository data" do
    project = create(:project, last_synced_at: 1.hour.ago, keywords: %w[testing],
      repository: { 'full_name' => 'ruby/tool', 'language' => 'Ruby' })
    list = create(:list, projects_count: 40)
    create(:list_project, list: list, project: project, category: 'Tools', sub_category: 'Testing',
      description: 'Run **tests**')
    create(:list_project, list: create(:list, projects_count: 2), project: project, name: 'Hidden entry')

    get project_path(project)
    assert_response :success
    assert_select 'article a[href=?]', list_path(list)
    assert_select 'article', text: %r{Tools / Testing}
    assert_select 'article strong', text: 'tests'
    assert_not_includes response.body, 'Hidden entry'
    assert_select 'aside a[href=?]', projects_path(keyword: 'testing')
    assert_select 'aside a[href=?]', projects_path(language: 'Ruby')
  end

  test "should return 404 when project owner is hidden" do
    hidden_owner = create(:owner, :hidden)
    project = create(:project, owner_record: hidden_owner)

    get project_path(project.slug)
    assert_response :not_found
  end

  test "should show project when owner is visible" do
    visible_owner = create(:owner)
    project = create(:project, owner_record: visible_owner)

    get project_path(project.slug)
    assert_response :success
  end

  test "should show project when no owner_record" do
    project = create(:project, owner_record: nil)

    get project_path(project.slug)
    assert_response :success
  end

  test "should show project with repository details" do
    project = create(:project,
      last_synced_at: 1.hour.ago,
      repository: {
        'host' => { 'name' => 'GitHub' },
        'description' => 'Test repository description',
        'owner' => 'testowner',
        'created_at' => '2023-01-01T00:00:00Z',
        'default_branch' => 'main',
        'last_synced_at' => '2023-12-01T00:00:00Z',
        'stargazers_count' => 100,
        'forks_count' => 10,
        'open_issues_count' => 5,
        'topics' => ['ruby', 'rails']
      }
    )

    get project_path(project.slug)
    assert_response :success
    assert_includes response.body, 'Test repository description'
    assert_includes response.body, 'GitHub'
    assert_select '.stat-card', text: /100\s+Stars/
  end

  test "index should exclude projects with hidden owners" do
    hidden_owner = create(:owner, :hidden)
    visible_owner = create(:owner)

    hidden_project = create(:project, owner_record: hidden_owner, last_synced_at: 1.hour.ago, repository: { "name" => "hidden" })
    visible_project = create(:project, owner_record: visible_owner, last_synced_at: 1.hour.ago, repository: { "name" => "visible" })

    get projects_path
    assert_response :success

    assert_not_includes assigns(:projects), hidden_project
    assert_includes assigns(:projects), visible_project
  end

  test "should return 404 when filtering by hidden owner" do
    hidden_owner = create(:owner, name: "hidden-owner", hidden: true)

    get projects_path(owner: "hidden-owner")
    assert_response :not_found
  end

  test "should return projects when filtering by visible owner" do
    visible_owner = create(:owner, name: "visible-owner")
    project = create(:project, owner: "visible-owner", owner_record: visible_owner, last_synced_at: 1.hour.ago, repository: { "name" => "test" })

    get projects_path(owner: "visible-owner")
    assert_response :success
    assert_includes assigns(:projects), project
  end

  test "should handle case-insensitive owner filtering" do
    visible_owner = create(:owner, name: "testowner")
    project = create(:project, owner: "TestOwner", owner_record: visible_owner, last_synced_at: 1.hour.ago, repository: { "name" => "test" })

    get projects_path(owner: "TestOwner")
    assert_response :success
    assert_includes assigns(:projects), project
  end

  test "should return 404 for hidden owner with different case" do
    hidden_owner = create(:owner, name: "hiddenowner", hidden: true)

    get projects_path(owner: "HiddenOwner")
    assert_response :not_found
  end

  test "lookup redirects conditional requests to the project" do
    project = create(:project, last_synced_at: 1.hour.ago)

    post lookup_projects_path, params: { url: project.url }, headers: { 'If-Modified-Since' => 1.day.from_now.httpdate }

    assert_redirected_to project_url(project)
  end

  test "project links leave slashes unencoded" do
    project = create(:project, url: "https://github.com/user/thing.js")

    assert_equal "/projects/github.com/user/thing.js", project_path(project)

    get project_path(project)
    assert_response :success
  end

  test "should show project when slashes are encoded once" do
    create(:project, url: "https://github.com/user/encoded")

    get "/projects/github.com%2Fuser%2Fencoded"
    assert_response :success
  end

  test "should redirect a double encoded slug to the project" do
    create(:project, url: "https://github.com/user/encoded")

    get "/projects/github.com%252Fuser%252Fencoded"
    assert_response :moved_permanently
    assert_redirected_to "/projects/github.com/user/encoded"
  end

  test "should keep query parameters named like route options when redirecting" do
    create(:project, url: "https://github.com/user/encoded")

    get "/projects/github.com%252Fuser%252Fencoded?action=show&topic=x"
    assert_redirected_to "/projects/github.com/user/encoded?action=show&topic=x"
  end

  test "should return 404 for a double encoded slug when project owner is hidden" do
    create(:project, url: "https://github.com/user/encoded", owner_record: create(:owner, :hidden))

    get "/projects/github.com%252Fuser%252Fencoded"
    assert_response :not_found
  end

  test "should return 404 for a null byte in the slug" do
    get "/projects/github.com/user/missing%00"
    assert_response :not_found
  end

  test "should return 404 for a double encoded null byte" do
    get "/projects/github.com%252Fuser%252Fmissing%2500"
    assert_response :not_found
  end

  test "should show project whose url ends with a slash" do
    project = create(:project, url: "https://example.org/tool/")

    assert_equal "/projects/example.org/tool/", project_path(project)

    get project_path(project)
    assert_response :success
    assert_select 'h1,h2', text: /example\.org\/tool\//

    get "/projects/example.org%252Ftool%252F"
    assert_redirected_to "/projects/example.org/tool/"
  end

  test "should show project when a slash is appended to its path" do
    project = create(:project, url: "https://github.com/user/plain")

    get "#{project_path(project)}/"
    assert_response :success
  end

  test "should return 404 for an unknown project" do
    get "/projects/github.com/user/missing"
    assert_response :not_found
  end
end
