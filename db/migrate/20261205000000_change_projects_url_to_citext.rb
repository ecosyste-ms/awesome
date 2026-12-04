class ChangeProjectsUrlToCitext < ActiveRecord::Migration[8.1]
  def up
    # Rebuilding the url index for the whole projects table can take longer
    # than the statement timeout set in database.yml.
    execute "SET LOCAL statement_timeout = 0"

    # Merge projects whose URLs only differ in letter case, keeping the one
    # whose URL matches its repository's html_url, otherwise the oldest.
    execute <<~SQL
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

    # Move each list's entry to the kept project unless the list already has one.
    execute <<~SQL
      UPDATE list_projects SET project_id = moved.keeper_id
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

    execute "DELETE FROM list_projects WHERE project_id IN (SELECT id FROM duplicate_projects)"
    execute "DELETE FROM projects WHERE id IN (SELECT id FROM duplicate_projects)"
    # Expire cached pages and JSON for kept projects that gained list entries.
    execute "UPDATE projects SET updated_at = NOW() WHERE id IN (SELECT keeper_id FROM duplicate_projects)"

    change_column :projects, :url, :citext
  end

  def down
    change_column :projects, :url, :string
  end
end
