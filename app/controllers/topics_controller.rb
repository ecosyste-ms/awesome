class TopicsController < ApplicationController
  def index
    scope = Topic.where('github_count > 99').order(github_count: :desc)

    scope = scope.search(params[:query]) if params[:query].present?

    @pagy, @topics = pagy(scope)
    raise ActiveRecord::RecordNotFound if @pagy.page > 1 && @topics.empty?
    fresh_when(@topics, public: true)
  end

  def suggestions
    scope = Topic.where('github_count > 99').order(github_count: :desc).not_language.suggestable.not_google.other_excluded.with_github_url
    @pagy, @topics = pagy(scope)
    raise ActiveRecord::RecordNotFound if @pagy.page > 1 && @topics.empty?
    fresh_when(@topics, public: true)
  end

  def show
    @topic = Topic.find_by_slug!(params[:id])

    extra = request.query_parameters.keys - ['page']
    if extra.any?
      redirect_to topic_path(@topic, page: params[:page]), status: :moved_permanently
      return
    end

    scope = @topic.projects.without_blocked_topics.order_by_stars.not_awesome_list
    @lists = @topic.lists.order_by_stars.limit(50)
    @pagy, @projects = pagy_countless(scope)
    raise ActiveRecord::RecordNotFound if @pagy.page > 1 && @projects.empty?
    fresh_when(@projects, public: true)
  end
end
