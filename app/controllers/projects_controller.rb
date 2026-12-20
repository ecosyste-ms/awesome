class ProjectsController < ApplicationController
  def show
    if params[:id].to_i.to_s == params[:id]
      @project = Project.find(params[:id])
      raise ActiveRecord::RecordNotFound if @project.has_blocked_topic?
      redirect_to @project, status: :moved_permanently
    else
      @project = find_by_requested_slug(Project)
      raise ActiveRecord::RecordNotFound if @project.has_blocked_topic?
      raise ActiveRecord::RecordNotFound if @project.owner_hidden?
      return redirect_to_slug(@project) if @encoded_slug
      fresh_when(@project, public: true)
    end
  end

  def index
    @filters = params.permit(:owner, :language, :keyword).to_h.compact_blank
    @scope = Project.not_awesome_list.where.not(last_synced_at: nil).with_repository.visible_owners.without_blocked_topics

    if @filters[:keyword]
      @scope = @scope.keyword(@filters[:keyword])
    end

    if @filters[:owner]
      owner_record = Owner.find_by(name: @filters[:owner].downcase)
      raise ActiveRecord::RecordNotFound if owner_record&.hidden?
      @scope = @scope.owner(@filters[:owner])
    end

    if @filters[:language]
      @scope = @scope.language(@filters[:language])
    end

    if params[:sort].present? || params[:order].present?
      sort = sanitize_sort(Project.sortable_columns.merge('last_synced_at' => 'last_synced_at'))
      if params[:order] == 'asc'
        @scope = @scope.order(sort.asc.nulls_last)
      else
        @active_sort = sort.to_s
        @scope = @scope.order(sort.desc.nulls_last)
      end
    else
      @active_sort = 'stars'
      @scope = @scope.order_by_stars
    end

    @pagy, @projects = pagy_countless(@scope)
    raise ActiveRecord::RecordNotFound if @projects.empty?
    fresh_when(@projects, public: true)
  end

  def lookup
    @project = Project.find_by(url: params[:url].downcase)
    raise ActiveRecord::RecordNotFound if @project&.has_blocked_topic?
    if @project.nil?
      @project = Project.create(url: params[:url].downcase)
      @project.sync_async
    end
    redirect_to @project
  end
end
