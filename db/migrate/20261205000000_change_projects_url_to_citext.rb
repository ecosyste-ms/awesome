class ChangeProjectsUrlToCitext < ActiveRecord::Migration[8.1]
  def up
    # Changing the type rebuilds the unique url index while projects is fully
    # locked, which can take longer than the statement timeout in database.yml.
    execute "SET LOCAL statement_timeout = 0"

    if select_value("SELECT 1 FROM projects WHERE url IS NOT NULL GROUP BY LOWER(url) HAVING COUNT(*) > 1 LIMIT 1")
      raise "Some project URLs only differ in letter case. Run rake projects:merge_case_duplicates, then migrate again."
    end

    change_column :projects, :url, :citext
  end

  def down
    change_column :projects, :url, :string
  end
end
