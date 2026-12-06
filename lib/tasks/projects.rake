require 'csv'

namespace :projects do
  desc 'sync projects'
  task :sync => :environment do
    Project.sync_least_recently_synced
  end

  desc 'import projects'
  task :import => :environment do
    Project.import_from_readme
  end

  desc 'discover projects'
  task :discover => :environment do
    Project.discover_via_topics
    Project.discover_via_keywords
  end

  desc 'merge projects whose urls only differ in letter case'
  task :merge_case_duplicates => :environment do
    connection = ActiveRecord::Base.connection

    ActiveRecord::Base.transaction do
      connection.execute("SET LOCAL statement_timeout = 0")

      # Of the projects whose URLs only differ in letter case, keep the one
      # whose URL matches its repository's html_url, otherwise the oldest.
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE duplicate_projects ON COMMIT DROP AS
        SELECT id, keeper_id FROM (
          SELECT id, FIRST_VALUE(id) OVER (
            PARTITION BY LOWER(url)
            ORDER BY (url = (repository ->> 'html_url')) IS TRUE DESC, id
          ) AS keeper_id
          FROM projects
          WHERE LOWER(url) IN (SELECT LOWER(url) FROM projects GROUP BY LOWER(url) HAVING COUNT(*) > 1)
        ) ranked
        WHERE id <> keeper_id
      SQL

      # Collect the lists with entries on removed projects before those entries
      # move to the kept projects.
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE affected_lists ON COMMIT DROP AS
        SELECT DISTINCT list_id FROM list_projects WHERE project_id IN (SELECT id FROM duplicate_projects)
      SQL

      # Move each list's entry to the kept project unless the list already has
      # one. Moved entries are touched so their cached JSON expires.
      moved = connection.update(<<~SQL)
        UPDATE list_projects SET project_id = moved.keeper_id, updated_at = NOW()
        FROM (
          SELECT DISTINCT ON (list_projects.list_id, duplicate_projects.keeper_id)
            list_projects.id, duplicate_projects.keeper_id
          FROM list_projects
          JOIN duplicate_projects ON duplicate_projects.id = list_projects.project_id
          WHERE NOT EXISTS (
            SELECT 1 FROM list_projects kept
            WHERE kept.list_id = list_projects.list_id AND kept.project_id = duplicate_projects.keeper_id
          )
          ORDER BY list_projects.list_id, duplicate_projects.keeper_id, list_projects.id
        ) moved
        WHERE list_projects.id = moved.id
      SQL

      # The entries left on removed projects repeat an entry their list already
      # has, so drop them. Then recount every list that had an entry on a
      # removed project and touch it so its cached pages and JSON expire.
      dropped = connection.delete("DELETE FROM list_projects WHERE project_id IN (SELECT id FROM duplicate_projects)")
      recounted = connection.update(<<~SQL)
        UPDATE lists SET updated_at = NOW(), projects_count = (
          SELECT COUNT(*) FROM list_projects WHERE list_projects.list_id = lists.id
        )
        WHERE id IN (SELECT list_id FROM affected_lists)
      SQL

      merged = connection.delete("DELETE FROM projects WHERE id IN (SELECT id FROM duplicate_projects)")
      # Expire cached pages and JSON for kept projects that gained list entries.
      kept = connection.update("UPDATE projects SET updated_at = NOW() WHERE id IN (SELECT keeper_id FROM duplicate_projects)")

      puts "[awesome] merged #{merged} case duplicate projects into #{kept} projects"
      puts "[awesome] moved #{moved} list entries, dropped #{dropped} and recounted #{recounted} lists"
    end
  end
end