require 'test_helper'
require 'rake'

class ListsTaskTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?('lists:clean_up')
  end

  test 'hourly sync adds newer default branch pushes once and leaves retries to the sweep' do
    previous = ENV['OPENDIGGER_ENABLED']
    SyncListWorker.clear
    travel_to Time.utc(2026, 12, 30, 7) do
      attrs = { repository: { 'default_branch' => 'main' }, last_synced_at: 5.hours.ago }
      pushed = create(:list, **attrs, url: 'https://github.com/Org/active')
      stale = create(:list, **attrs, url: 'https://github.com/org/stale', last_synced_at: 2.days.ago)
      create(:list, **attrs, url: 'https://github.com/org/failed', last_sync_attempt_at: 5.minutes.ago)
      create(:list, **attrs, url: 'https://github.com/org/current', last_synced_at: 1.hour.ago)
      create(:list, **attrs, url: 'https://github.com/org/other', repository: { 'default_branch' => 'Main' })
      events = %w[active active stale current failed other unknown].map do |name|
        { type: 'PushEvent', repo: { name: "org/#{name}" }, created_at: 2.hours.ago.iso8601,
          payload: { ref: 'refs/heads/main' } }.to_json
      end
      request = stub_request(:get, 'https://gharchive.open-digger.net/2026-12-30-5.json.gz')
        .to_return(body: Zlib.gzip(events.join("\n")))
      ENV.delete('OPENDIGGER_ENABLED')
      Rake::Task['lists:sync'].execute
      assert_not_requested request
      assert_equal [[stale.id]], SyncListWorker.jobs.pluck('args')

      SyncListWorker.clear
      ENV['OPENDIGGER_ENABLED'] = 'true'
      assert_no_difference 'List.count' do
        Rake::Task['lists:sync'].execute
      end
      assert_equal [[stale.id], [pushed.id]], SyncListWorker.jobs.pluck('args')
    end
  ensure
    SyncListWorker.clear
    ENV['OPENDIGGER_ENABLED'] = previous
  end

  test 'clean_up removes lists that have never resolved to a repository' do
    unresolved = create(:list, unresolved_attributes)
    join = create(:list_project, list: unresolved)
    kept = {
      'recently created' => create(:list, unresolved_attributes.merge(created_at: 29.days.ago)),
      'never attempted' => create(:list, unresolved_attributes.merge(last_sync_attempt_at: nil)),
      'repository fetched' => create(:list, unresolved_attributes.merge(repository: { 'full_name' => 'example/awesome' })),
      'previously synced' => create(:list, unresolved_attributes.merge(last_synced_at: 40.days.ago))
    }

    output, = capture_io { Rake::Task['lists:clean_up'].execute }

    assert_not List.exists?(unresolved.id)
    assert_not ListProject.exists?(join.id)
    assert Project.exists?(join.project_id)
    kept.each { |state, list| assert List.exists?(list.id), "expected #{state} list to be kept" }
    assert_includes output, 'removed 1 unresolved lists'
  end

  def unresolved_attributes
    { repository: nil, readme: nil, last_synced_at: nil, last_sync_attempt_at: 1.hour.ago, created_at: 31.days.ago }
  end
end
