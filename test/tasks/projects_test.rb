require 'test_helper'
require 'rake'

class ProjectsTaskTest < ActiveSupport::TestCase
  setup do
    Resolv.stubs(:getaddresses).with('github.com').returns(['93.184.216.34'])
    Rails.application.load_tasks unless Rake::Task.task_defined?('projects:sync')
    SyncProjectWorker.clear
  end

  teardown do
    SyncProjectWorker.clear
  end

  ['new', 'previously synced'].each do |state|
    test "sync task waits an hour before retrying a #{state} project" do
      freeze_time
      last_synced_at = state == 'new' ? nil : 2.days.ago
      cached_repository = { 'full_name' => 'user/repo', 'description' => 'Old description' }
      project = create(:project, repository: cached_repository, last_synced_at: last_synced_at)
      repository = cached_repository.merge('description' => 'Updated description', 'host' => { 'name' => 'GitHub' })
      stub_request(:get, project.url).to_return(status: 200)
      lookup = stub_request(:get, project.repos_api_url)
        .to_return(status: 503)
        .then.to_return(status: 200, body: repository.to_json)
      stub_request(:get, 'https://repos.ecosyste.ms/api/v1/hosts/GitHub/repositories/user/repo/ping')
        .to_return(status: 200, body: '{}')

      enqueue_projects
      assert_equal [project.id], SyncProjectWorker.jobs.map { |job| job['args'].first }
      SyncProjectWorker.drain
      assert_equal cached_repository, project.reload.repository
      if last_synced_at
        assert_equal last_synced_at, project.last_synced_at
      else
        assert_nil project.last_synced_at
      end
      assert_equal Time.current, project.last_sync_attempt_at

      enqueue_projects
      assert_empty SyncProjectWorker.jobs
      travel 1.hour - 1.second
      enqueue_projects
      assert_empty SyncProjectWorker.jobs

      travel 1.second
      enqueue_projects
      assert_equal [project.id], SyncProjectWorker.jobs.map { |job| job['args'].first }
      SyncProjectWorker.drain
      assert_equal repository, project.reload.repository
      assert_equal Time.current, project.last_synced_at
      assert_nil project.last_sync_attempt_at
      assert_requested lookup, times: 2

      enqueue_projects
      assert_empty SyncProjectWorker.jobs
    end
  end

  test 'merge_case_duplicates merges projects whose urls only differ in letter case' do
    # Case duplicates can only exist while projects.url is case-sensitive
    ActiveRecord::Base.connection.change_column :projects, :url, :string
    oldest = create(:project, url: 'https://github.com/owner/repo')
    kept = create(:project, url: 'https://github.com/Owner/Repo', repository: { 'html_url' => 'https://github.com/Owner/Repo' })
    newest = create(:project, url: 'https://github.com/OWNER/REPO')
    first_tool = create(:project, url: 'https://github.com/example/tool')
    second_tool = create(:project, url: 'https://github.com/Example/Tool')
    other = create(:project, url: 'https://github.com/other/repo')
    moved_entry = create(:list_project, project: oldest)
    shared_list = create(:list, projects_count: 3)
    create(:list_project, list: shared_list, project: kept)
    create(:list_project, list: shared_list, project: newest)
    create(:list_project, list: shared_list, project: second_tool)
    touched = [kept, moved_entry, moved_entry.list, shared_list]
    touched.each { |record| record.update_columns(updated_at: 1.day.ago) }

    output, = capture_io { Rake::Task['projects:merge_case_duplicates'].execute }

    assert_equal [kept.id, first_tool.id, other.id].sort, Project.pluck(:id).sort
    assert_equal kept.id, moved_entry.reload.project_id
    assert_equal [kept.id, first_tool.id].sort, shared_list.list_projects.pluck(:project_id).sort
    assert_equal [1, 2], [moved_entry.list, shared_list].map { |list| list.reload.projects_count }
    touched.each { |record| assert_operator record.reload.updated_at, :>, 1.hour.ago }
    assert_includes output, 'merged 3 case duplicate projects into 2 projects'
    assert_includes output, 'moved 2 list entries, dropped 1 and recounted 2 lists'
  ensure
    # The test's rollback restores the column too, but changing it here also
    # clears prepared statements that expect a varchar url.
    ActiveRecord::Base.connection.change_column :projects, :url, :citext
  end

  def enqueue_projects
    Rake::Task['projects:sync'].reenable
    Rake::Task['projects:sync'].invoke
  end
end
