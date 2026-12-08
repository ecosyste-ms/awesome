require 'test_helper'

class ListTest < ActiveSupport::TestCase
  teardown do
    SyncProjectWorker.clear
    SyncListWorker.clear
  end

  test 'detects the natural language of the README' do
    list = List.new(url: 'https://github.com/example/awesome-python-cn', readme: <<~README)
      # 精选 Python 资源

      一个精选的 Python 框架、库、软件和资源列表，帮助开发者快速找到需要的工具。

      ## Web 框架

      - [Django](https://github.com/django/django) - 一个高级的 Python Web 框架，鼓励快速开发和干净实用的设计。
      - [Flask](https://github.com/pallets/flask) - 一个轻量级的 Python Web 应用框架，易于上手并且可以扩展。
    README

    assert_equal 'zh', list.detect_natural_language
    assert_equal Encoding::UTF_8, list.detect_natural_language.encoding
  end

  test 'ignores code and URLs when detecting the natural language' do
    list = List.new(url: 'https://github.com/example/awesome-ruby-pt', readme: <<~README)
      # Ruby incrível

      Uma lista de bibliotecas e ferramentas para quem trabalha com Ruby.

      - [Rails](https://github.com/rails/rails) - Um framework web completo. Documentação: https://guides.rubyonrails.org/getting_started_with_rails_for_people_who_write_english_words.html

      ```ruby
      # Install the gem and then require it at the top of the file before using any of the helpers
      puts 'This is an English example that only contains code and should be ignored by the detection'
      ```

      Run `gem install rails --pre and then read the official getting started guide`.
    README

    assert_equal 'pt', list.detect_natural_language
  end

  test 'falls back to the description when the README has no prose' do
    list = List.new(url: 'https://github.com/example/awesome', readme: "```\nnpm install\n```\n", description: 'Список полезных ресурсов и инструментов для разработчиков')

    assert_equal 'ru', list.detect_natural_language
  end

  test 'does not guess the natural language without any prose' do
    assert_nil List.new(url: 'https://github.com/example/awesome', readme: "1234\n\n![badge](https://example.com/badge.svg)").detect_natural_language
    assert_nil List.new(url: 'https://github.com/example/awesome').detect_natural_language
  end

  test 'filters lists by natural language regardless of letter case' do
    traditional = create(:list, natural_language: 'zh-TW')
    create(:list, natural_language: 'zh')
    create(:list, natural_language: nil)

    assert_equal [traditional], List.natural_language('ZH-tw').to_a
  end

  test 'readme links skip links into the list itself' do
    list = List.new(url: 'https://github.com/example/awesome', readme: <<~README)
      ## Resources
      - [Tools](https://github.com/example/awesome#tools)
      - [Contributing](https://github.com/example/awesome/blob/main/contributing.md)
      - [Mirror](http://GitHub.com/Example/Awesome/)
      - [Tool](https://github.com/example/tool) - A tool.
    README

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme links keep repositories whose url starts with the list url' do
    list = List.new(url: 'https://github.com/example/awesome', readme: <<~README)
      ## Lists
      - [Node.js](https://github.com/example/awesome-nodejs) - Node.js packages.
      - [Electron](https://github.com/example/awesome-electron#readme) - Electron resources.
    README

    assert_equal ['https://github.com/example/awesome-nodejs', 'https://github.com/example/awesome-electron'],
      list.readme_links.map { |link| link[:url] }
  end

  test 'readme links skip links into the project homepage' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: { 'homepage' => 'https://project.example.com/' },
      readme: <<~README
        ## Resources
        - [Guide](https://project.example.com/guide) - Project documentation.
        - [Mirror](http://PROJECT.example.com) - Project homepage.
        - [Tool](https://github.com/example/tool) - A tool.
      README
    )

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme links exclude the exact shared platform homepage but keep hosted projects' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: { 'homepage' => 'https://github.com/' },
      readme: <<~README
        ## Resources
        - [Platform](https://github.com/) - Shared platform homepage.
        - [Tool](https://github.com/example/tool) - A tool.
      README
    )

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme links keep repositories under a shared platform owner homepage' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: { 'homepage' => 'https://github.com/example/' },
      readme: <<~README
        ## Resources
        - [Owner](https://github.com/example) - Owner page.
        - [Tool](https://github.com/example/tool/) - A tool.
      README
    )

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme link normalization preserves trailing slashes inside query values' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: {},
      readme: <<~README
        ## Resources
        - [Renderer](https://example.org/render/?target=/) - A renderer.
      README
    )

    assert_equal ['https://example.org/render?target=/'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme links ignore the homepage query when excluding project pages' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: { 'homepage' => 'https://project.example.com/?ref=gh' },
      readme: <<~README
        ## Resources
        - [Guide](https://project.example.com/guide) - Project documentation.
        - [Tool](https://github.com/example/tool) - A tool.
      README
    )

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'readme links deduplicate trailing slash variants' do
    list = List.new(
      url: 'https://github.com/example/project',
      repository: {},
      readme: <<~README
        ## Resources
        - [Tool](https://github.com/example/tool) - A tool.
        - [Tool again](https://github.com/example/tool/) - The same tool.
      README
    )

    assert_equal ['https://github.com/example/tool'], list.readme_links.map { |link| link[:url] }
  end

  test 'sync unhides a project whose matching list has too few project links' do
    readme = "## Projects\n" + (1..29).map do |n|
      "- [Project #{n}](https://github.com/example/project#{n}) - A project"
    end.join("\n")
    list = create(:list, url: 'https://github.com/example/not-a-list', readme: readme, repository: {})
    list.update_column(:displayable, true)
    project = create(:project, url: list.url)

    list.stubs(:check_url)
    list.stubs(:fetch_repository).returns(true)
    list.stubs(:fetch_readme).returns(true)

    assert_no_difference 'List.count' do
      list.sync
    end

    assert_not list.reload.displayable
    assert_not project.reload.list
  end

  test 'sync keeps a list whose readme has enough independent project links' do
    readme = "## Projects\n" + (1..30).map do |n|
      "- [Project #{n}](https://github.com/example/project#{n}) - A project"
    end.join("\n")
    list = create(:list, url: 'https://github.com/example/awesome-projects', readme: readme, repository: {}, projects_count: 0)
    project = create(:project, url: list.url)

    list.stubs(:check_url)
    list.stubs(:fetch_repository).returns(true)
    list.stubs(:fetch_readme).returns(true)

    assert_no_difference 'List.count' do
      list.sync
    end

    assert_equal 30, list.reload.projects_count
    assert_equal 30, list.list_projects.count
    assert list.displayable
    assert project.reload.list
  end
end
