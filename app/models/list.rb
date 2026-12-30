class List < ApplicationRecord
  include EcosystemsApiClient
  include SyncScheduling

  README_MAX_BYTES = 100_000
  SYNC_BATCH_SIZE = 100
  SYNC_RETRY_BATCH_SIZE = 10
  SYNC_RETRY_INTERVAL = 1.hour
  UNRESOLVED_RETENTION = 30.days

  def self.sortable_columns
    {
      'updated_at' => 'updated_at',
      'created_at' => 'created_at',
      'stars' => 'stars',
      'projects_count' => 'projects_count',
      'name' => 'name',
    }
  end

  validates :url, presence: true, format: { without: /\A.*\/\z/, message: "should not end with a slash" }

  has_many :list_projects, dependent: :destroy
  has_many :projects, through: :list_projects

  belongs_to :matching_project, foreign_key: :url, primary_key: :url, optional: true, class_name: 'Project'

  scope :active, -> { where("(repository ->> 'archived') = ?", 'false') }
  scope :archived, -> { where("(repository ->> 'archived') = ?", 'true') }
  scope :fork, -> { where("(repository ->> 'fork') = ?", 'true') }
  scope :source, -> { where("(repository ->> 'fork') = ?", 'false') }

  scope :template, -> { where("(repository ->> 'template') = ?", 'true') }
  scope :not_template, -> { where("(repository ->> 'template') IS DISTINCT FROM 'true'") }
  scope :not_from_template, -> { where("COALESCE(repository ->> 'template_full_name', '') = ''") }
  scope :from_template, -> { where("length(repository ->> 'template_full_name') > 0") }

  scope :with_readme, -> { where.not(readme: nil) }
  scope :with_repository, -> { where.not(repository: nil) }

  # e.g. deleted repositories or GitHub pages that aren't repositories
  scope :unresolved, -> {
    where(last_synced_at: nil, repository: nil)
      .where.not(last_sync_attempt_at: nil)
      .where('lists.created_at < ?', UNRESOLVED_RETENTION.ago)
  }

  scope :displayable, -> { where(displayable: true).not_template.not_from_template }
  scope :not_awesome_stars, -> { where.not('url LIKE ?', '%awesome-stars%') }
  
  scope :with_primary_language, -> { where.not(primary_language: nil) }
  scope :list_of_lists, -> { where(list_of_lists: true) }

  scope :topic, -> (keyword) { where("keywords @> ARRAY[?]::varchar[]", keyword) }
  scope :primary_language, -> (language) { where(primary_language: language) }
  scope :natural_language, -> (language) { where('LOWER(lists.natural_language) = ?', language.to_s.downcase) }

  scope :search, -> (query) { where('url ILIKE ? OR repository ->> \'description\' ILIKE ?', "%#{query}%", "%#{query}%") }

  scope :order_by_stars, -> { order(stars: :desc)  }

  before_save :set_stars
  before_save :set_keywords

  def set_stars
    self.stars = repository['stargazers_count'] if repository.present? && repository['stargazers_count'].present?
  end

  def set_keywords
    self.keywords = repository['topics'] if repository.present? && repository['topics'].present?
  end

  def self.find_by_slug(slug)
    find_by(url: "https://github.com/#{slug.downcase}")
  end

  def self.find_by_slug!(slug)
    find_by!(url: "https://github.com/#{slug.downcase}")
  end

  def slug
    url.gsub('https://github.com/', '').downcase
  end

  def to_param
    slug
  end

  before_save :set_displayable

  def self.remove_unresolved
    unresolved.destroy_all.length
  end

  def self.sync_least_recently_synced
    # Never-synced and stale lists get separate batches so lists that keep
    # failing to sync can't stop successfully synced lists from refreshing.
    new_ids = sync_candidate_ids(List.where(last_synced_at: nil))
    old_ids = sync_candidate_ids(List.where("last_synced_at < ?", 1.day.ago).order(:last_synced_at))

    ids = (new_ids + old_ids).uniq
    SyncListWorker.perform_bulk(ids.map { |id| [id] }) if ids.any?
    ids
  end

  def self.sync_pushed(hour, excluding:)
    lists = {}
    scope = with_repository.where.not(last_synced_at: nil).where(last_sync_attempt_at: nil)
    scope.where.not(id: excluding).where("url ILIKE 'https://github.com/%/%'").in_batches do |batch|
      batch.pluck(:id, :url, :last_synced_at, Arel.sql("repository ->> 'default_branch'")).each do |id, url, synced, branch|
        lists[[url.downcase.delete_prefix('https://github.com/'), branch]] = [id, synced] if branch.present?
      end
    end
    return if lists.empty?

    ids = Set.new
    OpenDiggerPushes.each(hour) do |name, branch, pushed|
      id, synced = lists[[name, branch]]
      ids << id if id && pushed > synced
    end
    SyncListWorker.perform_bulk(ids.map { |id| [id] }) if ids.any?
  end

  def to_s
    name
  end

  def name
    url.split('/').last
  end

  def set_displayable
    self.displayable = is_displayable?
  end

  def filtered_list_projects(filters)
    scope = list_projects.without_blocked_topics
    [:category, :sub_category].each do |field|
      value = filters[field.to_s]
      scope = scope.where("LOWER(list_projects.#{field}) = ?", value.downcase) if value.present?
    end
    if filters['language'].present?
      scope = scope.joins(:project).where("LOWER(projects.repository ->> 'language') = ?", filters['language'].downcase)
    end
    if filters['topic'].present?
      scope = scope.joins(:project).where('EXISTS (SELECT 1 FROM unnest(projects.keywords) AS keyword WHERE LOWER(keyword) = ?)', filters['topic'].downcase)
    end
    scope
  end

  def is_displayable?
    !fork? && !archived? && !template? && !from_template? && has_many_projects? && not_awesome_stars? && description.present? && !name.include?('?') && !topics.include?('starred')
  end

  def template?
    repository.present? && repository['template'] == true
  end

  def from_template?
    repository.present? && repository['template_full_name'].present?
  end

  def markdown_sort_key
    [-[stars.to_i, 0].max.to_s.length, name.downcase, url.downcase]
  end

  def self.markdown_topic_groups(lists)
    slugs = lists.flat_map(&:topics).map(&:downcase).uniq - (ignorable_topics + %w[awesome awesome-list awesome-lists])
    names = Topic.where(slug: slugs).pluck(:slug, :name).to_h
    lists.group_by { |list| list.markdown_topic(names.keys) }
      .sort_by { |slug, _| slug.to_s }
      .to_h { |slug, entries| [slug, { name: names[slug].presence || slug, lists: entries }] }
  end

  def markdown_topic(known_topics)
    candidates = (topics.map(&:downcase) & known_topics).sort
    matching_name = name.downcase.delete_prefix('awesome-').delete_suffix('-awesome')
    candidates.include?(matching_name) ? matching_name : candidates.first
  end

  def fork?
    repository.present? && repository['fork'] == true
  end

  def archived?
    repository.present? && repository['archived'] == true
  end

  def has_many_projects?
    projects_count && projects_count > 29
  end

  def not_awesome_stars?
    !url.include?('awesome-stars')
  end

  def self.topics
    List.displayable.pluck(:keywords).flatten.reject(&:blank?).group_by(&:itself).transform_values(&:count).sort_by{|k,v| v}.reverse
  end

  def self.top_topics
    Rails.cache.fetch('lists/top_topics', expires_in: 1.hour, race_condition_ttl: 10.seconds) do
      topics.first(500)
    end
  end

  def self.ignorable_topics
    ['hacktoberfest']
  end

  def sidebar_counts
    Rails.cache.fetch([self, 'sidebar_counts'], expires_in: 1.hour, race_condition_ttl: 10.seconds) do
      {
        generation: SecureRandom.hex(8),
        language: language_breakdown.first(10),
        category: category_counts,
        sub_category: sub_category_counts,
        topic: project_topics.first(50)
      }
    end
  end

  def project_topics
    @project_topics ||= projects.pluck(:keywords).flatten.reject(&:blank?).group_by(&:itself).transform_values(&:count).sort_by{|k,v| v}.reject{|k,v| List.ignorable_topics.include?(k) }.reverse
  end

  def shared_topics
    project_topics.first(topics.length).to_h.keys & topics
  end

  def percentage_shared_topics
    return nil if topics.length == 0
    (shared_topics.length.to_f / topics.length.to_f * 100).round(2)
  end

  def description
    if repository.present? && repository['description'].present?
      repository['description']
    elsif read_attribute(:description).present?
      read_attribute(:description)
    end
  end

  def awesome_description
    return if description.blank?
    d = description.gsub(/https?:\/\/\S+/, '').squish
    return if d.blank?
    d[0] = d[0].capitalize
    d.gsub!(/([.!?])\1+/, '\1')
    d.gsub!(/github/i, 'GitHub')
    d.gsub!(/javascript/i, 'JavaScript')
    d.gsub!(/MacOS/, 'macOS')
    d.gsub!(/OS X/, 'macOS')
    d.gsub!(/Mac OS X/, 'macOS')
    d.gsub!(/OSX/, 'macOS')
    d.gsub!(/Mac macOS/, 'macOS')
    d.gsub!(/youtube/i, 'YouTube')
    d.gsub!(/stackoverflow/i, 'Stack Overflow')
    d.gsub!(/Nodejs/i, 'Node.js')
    d << '.' unless d.end_with?('.', '!', '?')
    d
  end

  def last_updated_at
    return updated_at unless repository.present?
    return updated_at unless repository['updated_at'].present?
    Time.parse repository['updated_at']
  end

  def stars
    return 0 unless repository.present?
    repository['stargazers_count']
  end

  def forks
    return 0 unless repository.present?
    repository['forks_count']
  end

  def topics
    return [] unless repository.present?
    return [] unless repository['topics'].present?
    repository['topics']
  end

  def sync_async
    SyncListWorker.perform_async(id)
  end

  def sync
    check_url
    return if destroyed?
    unless fetch_repository && fetch_readme
      record_sync_attempt
      return
    end
    load_projects
    self.projects_count = list_projects.count
    set_primary_language
    set_list_of_lists
    set_natural_language
    update!(last_synced_at: Time.current, last_sync_attempt_at: nil)
    ping
  rescue => e
    Rails.logger.info "Error syncing #{url}: #{e.class}: #{e.message}"
    record_sync_attempt
  end

  def record_sync_attempt
    update_column(:last_sync_attempt_at, Time.current) if persisted?
  end

  def check_url
    response = PublicHttp.get(url, read_body: false)
    return unless response.success?
    update!(url: response.url)
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    Rails.logger.info "Duplicate url #{url}"
    Rails.logger.info e.class
    destroy
  rescue
    Rails.logger.info "Error checking url for #{url}"
  end

  def repository_url
    repo_url = github_pages_to_repo_url(url)
    return repo_url if repo_url.present?
    url
  end

  def github_pages_to_repo_url(github_pages_url)
    match = github_pages_url.chomp('/').match(/https?:\/\/(.+)\.github\.io\/(.+)/)
    return nil unless match
  
    username = match[1]
    repo_name = match[2]
  
    "https://github.com/#{username}/#{repo_name}"
  end

  def ping
    ping_urls.each do |url|
      ecosystems_api_get(url) rescue nil
    end
  end

  def ping_urls
    [repos_ping_url].compact
  end

  def repos_ping_url
    return unless repository.present?
    "https://repos.ecosyste.ms/api/v1/hosts/#{repository['host']['name']}/repositories/#{repository['full_name']}/ping"
  end

  def repos_api_url
    "https://repos.ecosyste.ms/api/v1/repositories/lookup?url=#{repository_url}"
  end

  def repos_url
    return unless repository.present?
    "https://repos.ecosyste.ms/hosts/#{repository['host']['name']}/repositories/#{repository['full_name']}"
  end

  def fetch_repository
    data = ecosystems_api_get(repos_api_url)
    return unless data
    self.repository = data
    self.save
  rescue
    Rails.logger.info "Error fetching repository for #{repository_url}"
    false
  end

  def readme_url
    return unless repository.present?
    "#{repository['html_url']}/blob/#{repository['default_branch']}/#{readme_file_name}"
  end

  def blob_url(path)
    return unless repository.present?
    "#{repository['html_url']}/blob/#{repository['default_branch']}/#{path}"
  end 

  def raw_url(path)
    return unless repository.present?
    "#{repository['html_url']}/raw/#{repository['default_branch']}/#{path}"
  end 

  def download_url
    return unless repository.present?
    repository['download_url']
  end

  def archive_url(path)
    return unless download_url.present?
    "https://archives.ecosyste.ms/api/v1/archives/contents?url=#{download_url}&path=#{path}"
  end

  def readme_file_name
    return unless repository.present?
    return unless repository['metadata'].present?
    return unless repository['metadata']['files'].present?
    repository['metadata']['files']['readme']
  end

  def fetch_readme
    if readme_file_name.blank? || download_url.blank?
      fetch_readme_fallback
    else
      json = ecosystems_api_get(archive_url(readme_file_name))
      return unless json

      self.readme = json['contents']
      self.save
    end
  rescue
    Rails.logger.info "Error fetching readme for #{repository_url}"
    fetch_readme_fallback
  end

  def fetch_readme_fallback
    file_name = readme_file_name.presence || 'README.md'
    response = PublicHttp.get(raw_url(file_name))
    return unless response.success?
    self.readme = response.body
    self.save
  rescue
    Rails.logger.info "Error fetching readme for #{repository_url}"
    false
  end

  def readme_url
    return unless repository.present?
    "#{repository['html_url']}/blob/#{repository['default_branch']}/#{readme_file_name}"
  end

  def parse_readme
    return [] unless readme.present?
    ReadmeParser.new(readme).parse_links
  end

  def load_projects
    return if readme.nil?

    links = readme_links

    # Batch insert/update instead of individual operations
    # This is MUCH faster than N individual find_or_create_by calls
    urls = links.map { |link| link[:url] }

    # Find existing projects in one query, keyed by URL regardless of letter
    # case to match the case-insensitive projects.url column
    existing_projects = Project.where(url: urls).index_by { |project| project.url.downcase }

    # Collect new projects to insert
    new_project_attrs = []
    projects_to_sync = []

    links.each do |link|
      url = link[:url]
      project = existing_projects[url.downcase]

      unless project
        new_project_attrs << { url: url, created_at: Time.current, updated_at: Time.current }
      end

      if project && project.last_synced_at.nil?
        projects_to_sync << project.id
      end
    end

    # Batch insert new projects
    if new_project_attrs.any?
      Project.insert_all(new_project_attrs, unique_by: :url)
      # Reload to get the newly created projects
      existing_projects = Project.where(url: urls).index_by { |project| project.url.downcase }
    end

    # Batch sync projects (max 100 at a time to avoid overwhelming queue)
    if projects_to_sync.any?
      SyncProjectWorker.perform_bulk(projects_to_sync.first(100).map { |id| [id] })
    end

    # Now handle list_projects association
    project_ids = existing_projects.values.map(&:id)
    existing_list_projects = list_projects.where(project_id: project_ids).index_by(&:project_id)

    list_projects_to_insert = []
    list_projects_to_update = []

    links.each do |link|
      project = existing_projects[link[:url].downcase]
      next unless project

      list_project = existing_list_projects[project.id]

      if list_project
        # Update existing
        list_projects_to_update << {
          id: list_project.id,
          name: link[:name],
          description: link[:description],
          category: link[:category],
          sub_category: link[:sub_category],
          updated_at: Time.current
        }
      else
        # Insert new
        list_projects_to_insert << {
          list_id: id,
          project_id: project.id,
          name: link[:name],
          description: link[:description],
          category: link[:category],
          sub_category: link[:sub_category],
          created_at: Time.current,
          updated_at: Time.current
        }
      end
    end

    ListProject.transaction do
      ListProject.insert_all(list_projects_to_insert) if list_projects_to_insert.any?
      ListProject.upsert_all(list_projects_to_update) if list_projects_to_update.any?
      list_projects.where.not(project_id: project_ids).delete_all
    end
  end

  def readme_links
    all_links = []

    parse_readme.each do |category, sub_categories|
      sub_categories.each do |sub_category, links|
        links.each do |link|
          next unless link[:url].present?
          next unless link[:url].start_with?('http')
          next if links_to_self?(link[:url])
          link[:category] = category
          link[:sub_category] = sub_category
          # strip anchor from url
          link[:url] = link[:url].split('#').first
          all_links << link
          
        end
      end
    end

    all_links.uniq { |link| link[:url].downcase }
  end

  # Links into the list's own repository (e.g. anchors, CONTRIBUTING.md) are
  # not projects, but repos that merely share the URL as a prefix are, e.g.
  # https://github.com/sindresorhus/awesome-nodejs on sindresorhus/awesome.
  def links_to_self?(link_url)
    link = link_url.downcase.sub(/\Ahttps?:\/\//, '').chomp('/')
    own = url.downcase.sub(/\Ahttps?:\/\//, '')
    link == own || link.start_with?("#{own}/", "#{own}#", "#{own}?")
  end

  def self.import_lists_from_sindresorhus
    list = List.find_or_create_by(url: 'https://github.com/sindresorhus/awesome')
    list.fetch_repository
    list.fetch_readme
    list.readme_links.each do |link|
      next unless link[:url].present?
      next unless link[:url].start_with?('https://github.com/')
      link[:url] = link[:url].chomp('/')

      existing = List.find_by(url: link[:url])
      next if existing.present? && existing.projects_count && existing.projects_count > 0

      l = List.find_or_create_by(url: link[:url])
      l.name = link[:name]
      l.description = link[:description]
      l.save
      l.sync_async
    end
  end

  def self.import_lists_from_topic(page: 1, topic: 'awesome-list', per_page: 1000)
    url = "https://repos.ecosyste.ms/api/v1/topics/#{topic}?per_page=#{per_page}&page=#{page}"
    json = ecosystems_api_get(url)
    return unless json

    # TODO pagination

    json['repositories'].each do |repo|
      url = repo['html_url'].chomp('/')

      existing = List.find_by(url: url)
      next if existing.present? && existing.projects_count && existing.projects_count > 0

      l = List.find_or_create_by(url: url)
      l.save
      l.sync_async
    end
  end

  def language_breakdown
    @language_breakdown ||= projects.pluck(Arel.sql('repository ->> \'language\'')).reject(&:blank?).group_by(&:itself).transform_values(&:count).sort_by{|k,v| v}.reverse
  end

  def set_primary_language
    if primarily_oss_repositories?
      # combine "TypeScript" and "JavaScript" into "JavaScript"
      breakdown = language_breakdown.map{|k,v| k == 'TypeScript' ? ['JavaScript', v] : [k, v] }

      # return nil unless one language is used by more than 50% of projects
      # TODO should consider projects_count as projects with a language, not all links
      return nil unless breakdown && breakdown.first && breakdown.first[1] > projects_with_language_count / 2 && breakdown.first[1] > 30
      self.primary_language = breakdown.first[0]
    else
      self.primary_language = nil
    end
  end 

  def set_natural_language
    self.natural_language = detect_natural_language
  end

  # e.g. en, zh or zh-TW; nil when it can't be reliably detected
  def detect_natural_language
    text = ReadmeParser.new(readme).text if readme.present?
    text = description if text.blank?
    return if text.blank?

    result = CLD.detect_language(text)
    result[:code].encode(Encoding::UTF_8) if result[:reliable] && result[:code] != 'un'
  end

  def projects_with_language_count
    projects.with_repository.map(&:language).compact.length
  end

  def set_list_of_lists
    if projects_count && projects_count > 0
      matching_lists_count = List.where(url: projects.pluck(:url)).count
    
      self.list_of_lists = matching_lists_count > projects.with_repository.count / 2 && matching_lists_count > 150
    else
      self.list_of_lists = false
    end
  end

  def primarily_oss_repositories?
    return false unless projects_count && projects_count > 0
    projects_with_repository_count = projects.with_repository.count
    return false unless projects_with_repository_count > 0
    projects_with_repository_count > projects_count / 2
  end

  def categories
    list_projects.pluck(:category).uniq.compact
  end

  def category_counts
    @category_counts ||= list_projects.group(:category).count.sort_by{|k,v| v}.reverse
  end

  def sub_categories
    list_projects.pluck(:sub_category).uniq.compact
  end

  def sub_category_counts
    @sub_category_counts ||= list_projects.group(:sub_category).count.sort_by{|k,v| v}.reverse
  end

  IGNORED_CATEGORIES = ['license', 'other', 'miscellaneous', 'misc', 'related', "other awesome lists", "related lists", 'contributing',
                        'footnotes', "table of contents", 'others', 'uncategorized', 'projects', 'software', 'other lists', 'general',
                        'official resources', 'other resources']

  def self.categories
    List.displayable
      .map(&:categories)
      .flatten
      .compact
      .map(&:downcase)
      .reject { |category| IGNORED_CATEGORIES.include?(category) }
      .group_by(&:itself)
      .transform_values(&:count)
      .sort_by { |_, v| v }
      .reverse
  end

  def self.sub_categories
    List.displayable
      .map(&:sub_categories)
      .flatten
      .compact
      .map(&:downcase)
      .reject { |category| IGNORED_CATEGORIES.include?(category) }
      .group_by(&:itself)
      .transform_values(&:count)
      .sort_by { |_, v| v }
      .reverse
  end  

  def self.combined_categories
    categories = List.categories.to_h
    sub_categories = List.sub_categories.to_h

    combined = categories.merge(sub_categories) do |key, oldval, newval|
      oldval + newval
    end
  end

  def self.count_category_usage(category)
    ListProject.where('category ILIKE ? OR sub_category ILIKE ?', category, category).count
  end

  def self.category_summary
    combined_categories.first(100).map do |category, count|
      { category: category, count: count, usage: count_category_usage(category) }
    end
  end

  def self.category_summary_csv
    csv = CSV.generate do |csv|
      csv << ['Category', 'Count', 'Usage']
      category_summary.each do |category|
        csv << [category[:category], category[:count], category[:usage]]
      end
    end
    csv
  end
end
