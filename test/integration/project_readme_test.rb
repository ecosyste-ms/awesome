require 'test_helper'

class ProjectReadmeTest < ActionDispatch::IntegrationTest
  test 'named anchors work alongside heading IDs' do
    project = create(:project, last_synced_at: 1.hour.ago, repository: { 'name' => 'tool' },
      readme: "[Install](#install)\n\n<a name=\"install\"></a>\n\n## Setup")

    get project_path(project)
    assert_select '.project-readme a[href="#readme-install"]'
    assert_select '.project-readme a#readme-install'
    assert_select '.project-readme h2#readme-setup'
  end

  test 'renders Markdown with repository links, images and local heading links' do
    project = create(:project, last_synced_at: 1.hour.ago, repository: {
      'html_url' => 'https://github.com/example/tool', 'default_branch' => 'main',
      'metadata' => { 'files' => { 'readme' => 'docs/README.md' } }
    }, readme: <<~MARKDOWN)
      [Install](#getting-started) · [Guide](guide.md) · ![Logo](../logo.png)
      [License](/LICENSE) ![Icon](/images/icon.png) ![Badge](//example.org/badge.png)

      ## Getting started

      | Name | Value |
      | ---- | ----- |
      | Tool | **Ruby** |

      ```ruby
      puts "Hello"
      ```

      - [x] Install
    MARKDOWN

    get project_path(project)
    assert_response :success
    assert_select '.project-readme' do
      assert_select 'h2#readme-getting-started', text: 'Getting started'
      assert_select 'a[href="#readme-getting-started"]', text: 'Install'
      assert_select 'a[href="https://github.com/example/tool/blob/main/docs/guide.md"]', text: 'Guide'
      assert_select 'img[src="https://github.com/example/tool/raw/main/logo.png"][alt="Logo"]'
      assert_select 'a[href="https://github.com/example/tool/blob/main/LICENSE"]', text: 'License'
      assert_select 'img[src="https://github.com/example/tool/raw/main/images/icon.png"]'
      assert_select 'img[src="https://example.org/badge.png"]'
      assert_select 'table td strong', text: 'Ruby'
      assert_select 'pre code', text: 'puts "Hello"'
      assert_select 'input[type=checkbox][disabled][checked]'
    end
  end

  test 'keeps HTML badges without scripts, styles or active controls' do
    project = create(:project, last_synced_at: 1.hour.ago, repository: { 'name' => 'tool' }, readme: <<~MARKDOWN)
      <p><img src="https://example.org/badge.png" onerror="alert(1)" style="position:fixed"></p>
      <script>alert(1)</script>

      [Bad](javascript:alert(1)) <a href="data:text/html,unsafe">Bad</a>
      <input type="submit" onclick="alert(1)">
    MARKDOWN

    get project_path(project)
    assert_response :success
    assert_select '.project-readme' do
      assert_select 'img[src="https://example.org/badge.png"]'
      assert_select 'script, [style], [onerror], [onclick], a[href], input:not([disabled])', count: 0
    end
  end

  test 'keeps non-Markdown readmes as escaped text' do
    project = create(:project, last_synced_at: 1.hour.ago,
      repository: { 'metadata' => { 'files' => { 'readme' => 'README.rst' } } },
      readme: "Example\n=======\n<script>unsafe</script>")

    get project_path(project)
    assert_select '.project-readme pre', text: project.readme
    assert_select '.project-readme script', count: 0
  end
end
