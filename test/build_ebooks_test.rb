require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

class BuildEbooksTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  DATE_PATTERN = /最后编辑日期：\d{4}-\d{2}-\d{2}（UTC）。/

  def setup
    @directory = Dir.mktmpdir("easypeasy-build-test-")
    FileUtils.cp_r(File.join(ROOT, "_chapters"), @directory)
    FileUtils.mkdir_p(File.join(@directory, "scripts"))
    FileUtils.cp(File.join(ROOT, "scripts/build-ebooks.rb"), File.join(@directory, "scripts"))
    %w[README.md _config.yml].each { |name| FileUtils.cp(File.join(ROOT, name), @directory) }
    @bin = File.join(@directory, "bin")
    @capture = File.join(@directory, "capture")
    FileUtils.mkdir_p([@bin, @capture])
    File.write(File.join(@bin, "pandoc"), <<~'RUBY')
      #!/usr/bin/env ruby
      require "fileutils"
      format = ARGV.include?("--pdf-engine=xelatex") ? "pdf" : "epub"
      exit 1 if ENV["FAIL_FORMAT"] == format
      File.write(File.join(ENV.fetch("CAPTURE"), "#{format}.args"), ARGV.join("\n"))
      if format == "pdf"
        ARGV.grep(/\.md\z/).each do |path|
          FileUtils.cp(path, File.join(ENV.fetch("CAPTURE"), File.basename(path)))
        end
      end
      signature = format == "pdf" ? "%PDF-" : "PK\x03\x04"
      File.binwrite(ARGV.fetch(ARGV.index("-o") + 1), "#{signature}generated #{format}")
    RUBY
    File.chmod(0o755, File.join(@bin, "pandoc"))
    @dated_files = ["README.md", "_chapters/000-front/000-translators-note.md"]
    @dated_files.each do |name|
      path = File.join(@directory, name)
      File.write(path, File.read(path).sub(DATE_PATTERN, "最后编辑日期：2000-01-01（UTC）。"))
    end
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def run_build(extra_env = {})
    env = {"PATH" => "#{@bin}:#{ENV.fetch('PATH')}", "CAPTURE" => @capture}.merge(extra_env)
    Open3.capture3(env, RbConfig.ruby, "scripts/build-ebooks.rb", chdir: @directory)
  end

  def test_builds_both_formats_with_ordered_titled_chapters_and_updates_dates
    _stdout, stderr, status = run_build
    assert status.success?, stderr

    prepared = Dir.glob(File.join(@capture, "*.md")).sort
    assert_equal 35, prepared.length
    assert_match(/\A# 第零章 译者按\n/, File.read(prepared[0]))
    assert_match(/\A# 引言\n/, File.read(prepared[1]))
    assert_match(/\A# 第 1 章 简易方法\n/, File.read(prepared[2]))
    assert_match(/\A# 第 31 章 当下\n/, File.read(prepared[-3]))
    assert_match(/\A# 译者的碎碎念\n/, File.read(prepared[-2]))
    assert_match(/\A# 资源\n/, File.read(prepared[-1]))
    assert_includes File.read(prepared[-1]), "https://0bo.github.io/easypeasy/assets/resources/meditations.pdf"
    refute_includes File.read(prepared[1]), "<iframe"

    today = Time.now.utc.strftime("%Y-%m-%d")
    @dated_files.each do |name|
      assert_includes File.read(File.join(@directory, name)), "最后编辑日期：#{today}（UTC）。"
    end
    assert_match(/\A# 第零章 译者按\n\n\s*\*\*最后编辑日期：#{today}（UTC）。\*\*/, File.read(prepared[0]))
    assert_equal "%PDF-generated pdf", File.read(File.join(@directory, "easypeasy.pdf"))
    assert_equal "PK\x03\x04generated epub", File.binread(File.join(@directory, "easypeasy.epub"))
    assert_includes File.read(File.join(@capture, "epub.args")), "--epub-cover-image=assets/images/easypeasy.png"
  end

  def test_readme_note_and_reading_entry_points_match_the_first_chapter
    note = File.read(File.join(@directory, @dated_files.last))
    front_matter, body = note.delete_prefix("---\n").split("---\n", 2)
    readme = File.read(File.join(@directory, "README.md"))
    readme_note = readme.split("## 译者按\n\n", 2).last.split("\n## 在线阅读", 2).first
    assert_match(/\A\*\*最后编辑日期：2000-01-01（UTC）。\*\*/, readme_note)
    refute_includes readme, "第零章"
    assert_includes readme, "**网络色情**"
    refute_includes readme, "--网络色情--"
    assert_equal body.strip, readme_note.strip

    slug = YAML.safe_load(front_matter).fetch("slug")
    config = YAML.safe_load_file(File.join(@directory, "_config.yml"))
    links = [
      config.fetch("bookcrumbs").fetch("book_url"),
      config.fetch("sidebar_nav_top").first.fetch("url"),
      config.fetch("bottom_nav").first.fetch("url")
    ]
    assert_equal ["_chapters/000-front/000-translators-note.md"],
      Dir.chdir(@directory) { Dir.glob("_chapters/**/*.md").sort.first(1) }
    assert links.all? { |link| link == "/#{slug}.html" }
  end

  def test_failed_epub_build_preserves_existing_outputs_and_dates
    %w[pdf epub].each { |format| File.write(File.join(@directory, "easypeasy.#{format}"), "old #{format}") }
    _stdout, stderr, status = run_build("FAIL_FORMAT" => "epub")
    refute status.success?
    assert_includes stderr, "EPUB 生成失败"
    %w[pdf epub].each { |format| assert_equal "old #{format}", File.read(File.join(@directory, "easypeasy.#{format}")) }
    @dated_files.each do |name|
      assert_includes File.read(File.join(@directory, name)), "最后编辑日期：2000-01-01（UTC）。"
    end
  end

  def test_workflow_builds_every_master_revision_and_does_not_publish_stale_results
    workflow = YAML.safe_load_file(File.join(ROOT, ".github/workflows/deploy-pages.yml"))
    assert_equal ["master"], workflow.fetch(true).fetch("push").fetch("branches")
    refute workflow.fetch(true).fetch("push").key?("paths")
    assert workflow.fetch("concurrency").fetch("cancel-in-progress")

    publish = workflow.fetch("jobs").fetch("build-ebooks").fetch("steps")
      .find { |step| step["name"] == "Commit ebooks and revision dates" }.fetch("run")
    File.write(File.join(@bin, "git"), <<~'RUBY')
      #!/usr/bin/env ruby
      File.open(ENV.fetch("GIT_CALLS"), "a") { |file| file.puts(ARGV.join(" ")) }
      if ARGV.first == "ls-remote"
        puts "#{ENV.fetch('REMOTE_HEAD')}\trefs/heads/master"
      elsif ARGV.first == "diff"
        exit 1
      end
    RUBY
    File.chmod(0o755, File.join(@bin, "git"))
    calls = File.join(@capture, "git-calls")
    env = {"PATH" => "#{@bin}:#{ENV.fetch('PATH')}", "GIT_CALLS" => calls,
           "GITHUB_SHA" => "original", "REMOTE_HEAD" => "newer"}
    _stdout, stderr, status = Open3.capture3(env, "bash", "-eo", "pipefail", "-c", publish, chdir: @directory)
    assert status.success?, stderr
    assert_equal ["ls-remote --exit-code origin refs/heads/master"], File.readlines(calls, chomp: true)

    File.write(calls, "")
    env["REMOTE_HEAD"] = "original"
    _stdout, stderr, status = Open3.capture3(env, "bash", "-eo", "pipefail", "-c", publish, chdir: @directory)
    assert status.success?, stderr
    assert_includes File.readlines(calls, chomp: true), "push origin HEAD:refs/heads/master"
  end
end
