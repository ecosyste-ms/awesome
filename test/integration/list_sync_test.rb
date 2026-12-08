require 'test_helper'

class ListSyncTest < ActionDispatch::IntegrationTest
  setup do
    Resolv.stubs(:getaddresses).with('github.com').returns(['93.184.216.34'])
    @list = create(:list, projects_count: 0, readme: nil, repository: {
      'html_url' => 'https://github.com/example/awesome',
      'default_branch' => 'main',
      'host' => { 'name' => 'GitHub' },
      'full_name' => 'example/awesome'
    })
    stub_request(:get, @list.url).to_return(status: 200)
    stub_request(:get, @list.repos_api_url).to_return(status: 200, body: @list.repository.to_json)
    stub_request(:get, @list.repos_ping_url).to_return(status: 200, body: '{}')
    @readme_url = @list.raw_url('README.md')
  end

  teardown do
    SyncProjectWorker.clear
    SyncListWorker.clear
  end

  test 'sync removes obsolete joins while retaining projects and other lists' do
    retained = create(:project, last_synced_at: Time.current)
    removed = create(:project, last_synced_at: Time.current)
    other_join = create(:list_project, project: removed)
    stub_request(:get, @readme_url).to_return(body: <<~README)
      ## Tools
      - [Retained](#{retained.url}) - Original description
      - [Removed](#{removed.url}) - Removed description
    README
    SyncListWorker.new.perform(@list.id)
    retained_join = @list.list_projects.find_by!(project: retained)
    assert_equal 2, @list.reload.projects_count
    assert_equal 2, @list.list_projects.count

    stub_request(:get, @readme_url).to_return(body: <<~README)
      ## Software
      ### Analysis
      - [Renamed](#{retained.url}#usage) - Updated description
      - [Added](https://github.com/example/new-project) - New description
    README
    SyncListWorker.new.perform(@list.id)

    assert_equal [retained.url, 'https://github.com/example/new-project'].sort, @list.projects.pluck(:url).sort
    assert_equal 2, @list.reload.projects_count
    assert_equal 2, @list.list_projects.count
    assert_equal ['Renamed', 'Updated description', 'Software', 'Analysis'],
      retained_join.reload.attributes.values_at('name', 'description', 'category', 'sub_category')
    assert Project.exists?(removed.id)
    assert ListProject.exists?(other_join.id)

    SyncListWorker.new.perform(@list.id)
    assert_equal 2, @list.list_projects.count
  end

  ['# Empty list', ''].each do |readme|
    test "sync removes all joins for a successfully fetched README #{readme.inspect}" do
      project = create(:project, last_synced_at: Time.current)
      create(:list_project, list: @list, project: project)
      stub_request(:get, @readme_url).to_return(body: readme)

      SyncListWorker.new.perform(@list.id)

      assert_empty @list.list_projects.reload
      assert_equal 0, @list.reload.projects_count
      assert Project.exists?(project.id)
    end
  end

  test 'sync preserves joins when no README is available' do
    join = create(:list_project, list: @list)
    stub_request(:get, @readme_url).to_return(status: 503)

    SyncListWorker.new.perform(@list.id)

    assert ListProject.exists?(join.id)
    assert_nil @list.reload.readme
    assert_in_delta Time.current, @list.last_sync_attempt_at, 1.second
  end

  test 'a failed repository lookup records the attempt without advancing the sync timestamp' do
    @list.update_columns(last_synced_at: 2.days.ago)
    synced_at = @list.reload.last_synced_at
    stub_request(:get, @list.repos_api_url).to_return(status: 503)
    readme = stub_request(:get, @readme_url)

    SyncListWorker.new.perform(@list.id)

    assert_equal synced_at, @list.reload.last_synced_at
    assert_in_delta Time.current, @list.last_sync_attempt_at, 1.second
    assert_not_requested readme
  end

  test 'sync follows a redirect to a URL no other list tracks' do
    stub_request(:get, @list.url).to_return(status: 301, headers: { 'Location' => 'https://github.com/example/renamed' })
    stub_request(:get, 'https://github.com/example/renamed').to_return(status: 200)
    stub_request(:get, 'https://repos.ecosyste.ms/api/v1/repositories/lookup?url=https://github.com/example/renamed')
      .to_return(status: 200, body: @list.repository.to_json)
    stub_request(:get, @readme_url).to_return(body: '- [Example](https://example.com/example) - Example project')

    SyncListWorker.new.perform(@list.id)

    assert_equal 'https://github.com/example/renamed', @list.reload.url
    assert_in_delta Time.current, @list.last_synced_at, 1.second
  end

  test 'sync removes a list that redirects to a URL another list tracks' do
    tracked = create(:list, url: 'https://github.com/example/renamed')
    join = create(:list_project, list: @list)
    stub_request(:get, @list.url).to_return(status: 301, headers: { 'Location' => tracked.url })
    stub_request(:get, tracked.url).to_return(status: 200)

    assert_difference 'List.count', -1 do
      SyncListWorker.new.perform(@list.id)
    end

    assert_not List.exists?(@list.id)
    assert_not ListProject.exists?(join.id)
    assert_equal 'https://github.com/example/renamed', tracked.reload.url
    assert_not_requested :get, @list.repos_api_url
  end

  test 'a successful sync clears the retry marker' do
    @list.update_columns(last_synced_at: nil, last_sync_attempt_at: 2.hours.ago)
    stub_request(:get, @readme_url).to_return(body: '- [Example](https://example.com/example) - Example project')

    SyncListWorker.new.perform(@list.id)

    assert_in_delta Time.current, @list.reload.last_synced_at, 1.second
    assert_nil @list.last_sync_attempt_at
  end

  test 'sync preserves current joins when the README fetch fails' do
    join = create(:list_project, list: @list, project: create(:project, last_synced_at: Time.current))
    @list.update!(readme: "- [Existing](#{join.project.url})\n", projects_count: 1)
    stub_request(:get, @readme_url).to_return(status: 503)

    SyncListWorker.new.perform(@list.id)

    assert_equal [join.id], @list.list_projects.pluck(:id)
    assert_equal 1, @list.reload.projects_count
  end

  test 'sync rolls back join changes if an update fails' do
    retained = create(:list_project, list: @list, project: create(:project, last_synced_at: Time.current))
    removed = create(:list_project, list: @list)
    stub_request(:get, @readme_url).to_return(body: <<~README)
      - [Retained](#{retained.project.url})
      - [Added](https://github.com/example/new-project)
    README
    ListProject.expects(:upsert_all).raises(ActiveRecord::StatementInvalid)

    SyncListWorker.new.perform(@list.id)

    assert_equal [retained.id, removed.id].sort, @list.list_projects.pluck(:id).sort
  end

  test 'repeated source URLs do not prevent updates or removal of obsolete entries' do
    retained = create(:project, url: 'https://example.com/retained', last_synced_at: Time.current)
    retained_join = create(:list_project, list: @list, project: retained, name: 'Old name', category: 'Old language')
    removed = create(:list_project, list: @list)
    stub_request(:get, @readme_url).to_return(body: <<~README)
      ## Software
      - [Current name](https://example.com/retained) - Current description
      - [Repeated](https://example.com/retained#usage) - Another mention
    README

    SyncListWorker.new.perform(@list.id)

    assert_equal [retained_join.id], @list.list_projects.reload.pluck(:id)
    assert_equal 'Current name', retained_join.reload.name
    assert_equal 'Software', retained_join.category
    assert_equal 1, @list.reload.projects_count
    assert_not ListProject.exists?(removed.id)
  end

  test 'sync links entries to tracked projects regardless of URL letter case' do
    project = create(:project, url: 'https://github.com/Example/Tool', last_synced_at: Time.current)
    stub_request(:get, @readme_url).to_return(body: <<~README)
      ## Software
      - [Tool](https://github.com/example/tool) - Lowercase link
      - [Tool again](https://github.com/EXAMPLE/TOOL#readme) - Uppercase link
    README

    2.times do
      assert_no_difference 'Project.count' do
        SyncListWorker.new.perform(@list.id)
      end

      assert_nil @list.reload.last_sync_attempt_at
      assert_equal [project.id], @list.list_projects.pluck(:project_id)
      assert_equal 1, @list.projects_count
    end
    assert_equal 'Tool', @list.list_projects.first.name
  end

  test 'a failed import does not advance the successful sync timestamp' do
    @list.update_columns(last_synced_at: 2.days.ago, projects_count: 10)
    synced_at = @list.reload.last_synced_at
    stub_request(:get, @readme_url).to_return(body: '- [New](https://example.com/new) - New project')
    ListProject.expects(:insert_all).raises(ActiveRecord::StatementInvalid, 'Import failed')

    SyncListWorker.new.perform(@list.id)

    assert_equal synced_at, @list.reload.last_synced_at
    assert_equal 10, @list.projects_count
    assert_in_delta Time.current, @list.last_sync_attempt_at, 1.second
  end

  test 'lists that keep failing do not stop stale lists from being refreshed' do
    @list.update_columns(last_synced_at: 1.hour.ago)
    failing = create_list(:list, List::SYNC_BATCH_SIZE, last_synced_at: nil, last_sync_attempt_at: 2.hours.ago)
    new_lists = create_list(:list, List::SYNC_BATCH_SIZE, last_synced_at: nil, last_sync_attempt_at: nil)
    recently_failed = create(:list, last_synced_at: nil, last_sync_attempt_at: 30.minutes.ago)
    stale = create_list(:list, 2, last_synced_at: 2.days.ago)

    List.sync_least_recently_synced

    queued_ids = SyncListWorker.jobs.map { |job| job['args'].first }
    assert_equal List::SYNC_BATCH_SIZE + stale.length, queued_ids.length
    assert_equal stale.map(&:id).sort, (queued_ids & stale.map(&:id)).sort
    assert_equal List::SYNC_RETRY_BATCH_SIZE, (queued_ids & failing.map(&:id)).length
    assert_equal List::SYNC_BATCH_SIZE - List::SYNC_RETRY_BATCH_SIZE, (queued_ids & new_lists.map(&:id)).length
    assert_not_includes queued_ids, recently_failed.id
    assert_not_includes queued_ids, @list.id
  end

  test 'sync imports table descriptions and resets categories without importing badges' do
    stub_request(:get, @readme_url).to_return(body: <<~README)
      ## APIs
      ### Security
      | API | Description | Auth |
      | --- | --- | --- |
      | [Bug Bounty](https://example.com/bugs) | Write-ups from hunters | No |
      | [Animals](https://example.com/animals) | Animal facts | No |
      ## Software
      - [Example](https://example.com/software) - See the [source](https://example.com/source) `MIT`.
      - [![CC0](https://example.com/badge.svg)](https://example.com/license)
    README

    SyncListWorker.new.perform(@list.id)

    entries = @list.list_projects.reload.index_by(&:name)
    assert_equal %w[Animals Bug\ Bounty Example], entries.keys.sort
    assert_equal 'Write-ups from hunters', entries.fetch('Bug Bounty').description
    assert_equal 'Animal facts', entries.fetch('Animals').description
    assert_equal 'Security', entries.fetch('Animals').sub_category
    assert_nil entries.fetch('Example').sub_category
    assert_equal 'See the [source](https://example.com/source) `MIT`.', entries.fetch('Example').description
  end

  test 'sync preserves multiline descriptions on the list page' do
    readme = +<<~'README'
      ## Tools
      - [Tool](https://example.org/tool) - First line
        second line\
        third line
    README
    # The list page requires at least 30 projects.
    29.times { |i| readme << "- [Project #{i}](https://example.org/project-#{i})\n" }
    stub_request(:get, @readme_url).to_return(body: readme)

    SyncListWorker.new.perform(@list.id)

    description = @list.list_projects.find_by!(name: 'Tool').description
    assert_equal "First line\nsecond line\\\nthird line", description

    get list_path(@list.reload)

    assert_response :success
    breaks = css_select('#list-entries a[href="https://example.org/tool"] ~ br')
    assert_equal ['second line', 'third line'], breaks.map { |br| br.next_sibling.text.strip }
  end

  test 'sync records the natural language of the README' do
    stub_request(:get, @readme_url).to_return(body: <<~README)
      # Awesome Deutschland

      Eine kuratierte Liste mit nützlichen Werkzeugen, Behörden und Diensten für Menschen, die in Deutschland leben oder arbeiten.

      ## Werkzeuge
      - [Beispiel](https://example.com/beispiel) - Ein Werkzeug, das die Steuererklärung deutlich einfacher macht.
    README

    SyncListWorker.new.perform(@list.id)

    assert_equal 'de', @list.reload.natural_language
  end
end
