class ListProject < ApplicationRecord
  belongs_to :list
  belongs_to :project

  scope :without_blocked_topics, -> { left_joins(:project).merge(Project.without_blocked_topics) }

  def self.preload_entry_projects(entries)
    ActiveRecord::Associations::Preloader.new(
      records: entries,
      associations: :project,
      scope: Project.select(:id, :url, :repository, :updated_at)
    ).call
  end

  def to_s
    project.try(:name) || name
  end

  def url
    project.try(:url) || find_url
  end

  def find_url
    list.readme_links.first{|link| link[:name] == name}.try(:[], :url)
  end
end
