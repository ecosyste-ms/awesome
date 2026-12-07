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

      # Reads only the url index, so the repository JSON below is fetched for
      # the duplicates alone.
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE duplicate_urls ON COMMIT DROP AS
        SELECT url FROM (
          SELECT url, COUNT(*) OVER (PARTITION BY LOWER(url)) AS copies
          FROM projects
          WHERE url IS NOT NULL
        ) counted
        WHERE copies > 1
      SQL
      connection.execute("ANALYZE duplicate_urls")

      # Of the projects whose URLs only differ in letter case, keep the one
      # whose URL matches its repository's html_url, otherwise the oldest.
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE duplicate_projects ON COMMIT DROP AS
        SELECT id, keeper_id FROM (
          SELECT projects.id, FIRST_VALUE(projects.id) OVER (
            PARTITION BY LOWER(projects.url)
            ORDER BY (projects.url = (projects.repository ->> 'html_url')) IS TRUE DESC, projects.id
          ) AS keeper_id
          FROM projects
          JOIN duplicate_urls ON duplicate_urls.url = projects.url
        ) ranked
        WHERE id <> keeper_id
      SQL

      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE affected_lists ON COMMIT DROP AS
        SELECT DISTINCT list_id FROM list_projects WHERE project_id IN (SELECT id FROM duplicate_projects)
      SQL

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

      dropped = connection.delete("DELETE FROM list_projects WHERE project_id IN (SELECT id FROM duplicate_projects)")
      recounted = connection.update(<<~SQL)
        UPDATE lists SET updated_at = NOW(), projects_count = (
          SELECT COUNT(*) FROM list_projects WHERE list_projects.list_id = lists.id
        )
        WHERE id IN (SELECT list_id FROM affected_lists)
      SQL

      merged = connection.delete("DELETE FROM projects WHERE id IN (SELECT id FROM duplicate_projects)")
      kept = connection.update("UPDATE projects SET updated_at = NOW() WHERE id IN (SELECT keeper_id FROM duplicate_projects)")

      puts "[awesome] merged #{merged} case duplicate projects into #{kept} projects"
      puts "[awesome] moved #{moved} list entries, dropped #{dropped} and recounted #{recounted} lists"
    end
  end
end