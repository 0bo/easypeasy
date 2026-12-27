#!/usr/bin/env ruby

require "fileutils"
require "tmpdir"
require "yaml"

Dir.chdir(File.expand_path("..", __dir__))

date = Time.now.utc.strftime("%Y-%m-%d")
date_pattern = /^\*\*最后编辑日期：\d{4}-\d{2}-\d{2}（UTC）。\*\*$/
date_line = "**最后编辑日期：#{date}（UTC）。**"
dated_files = ["README.md", "_chapters/000-front/000-translators-note.md"]
chapters = Dir.glob("_chapters/**/*.md").sort
abort "没有找到章节文件" if chapters.empty?

sources = (chapters + dated_files).uniq.to_h { |path| [path, File.read(path, encoding: "UTF-8")] }
dated_files.each do |path|
  abort "#{path} 中必须有且仅有一个生成日期" unless sources.fetch(path).scan(date_pattern).length == 1
end
config = YAML.safe_load_file("_config.yml")

Dir.mktmpdir("easypeasy-ebooks-") do |dir|
  chapter_number = 0
  prepared = chapters.each_with_index.map do |path, index|
    source = sources.fetch(path)
    source = source.sub(date_pattern, date_line) if dated_files.include?(path)
    front_matter = /\A---\r?\n(.*?)\r?\n---\r?\n/m.match(source)
    abort "#{path} 缺少 YAML 头信息" unless front_matter

    metadata = YAML.safe_load(front_matter[1])
    title = metadata.is_a?(Hash) && metadata["title"]
    abort "#{path} 缺少章节标题" unless title.is_a?(String) && !title.empty?

    unless path.start_with?("_chapters/000-front/", "_chapters/999-back/")
      chapter_number += 1
      title = "第 #{chapter_number} 章 #{title}"
    end

    body = front_matter.post_match
    body = body.gsub("/assets/", "assets/")
    body = body.gsub(%r{\]\(assets/resources/([^)]+)\)}, '](https://0bo.github.io/easypeasy/assets/resources/\1)')
    body = body.gsub(%r{<iframe\b[^>]*src="([^"]+)"[^>]*></iframe>}, '[引言视频](\1)')
    body = body.gsub(%r{<img src="([^"]+)" alt="([^"]+)"[^>]*>}, '![\2](\1)')
    body = body.gsub(/^# (.+)$/, '## \1')

    output = File.join(dir, format("%03d.md", index))
    File.write(output, "# #{title}\n\n#{body}")
    output
  end

  common = [
    "--from=markdown+smart", "--standalone", "--resource-path=.",
    "--toc", "--toc-depth=2",
    "--metadata", "title=#{config.fetch('title')}",
    "--metadata", "author=#{config.fetch('author')}",
    "--metadata", "lang=#{config.fetch('lang')}"
  ]

  pdf = File.join(dir, "easypeasy.pdf")
  epub = File.join(dir, "easypeasy.epub")
  pdf_options = ["--pdf-engine=xelatex", "-V", "CJKmainfont=Noto Sans CJK SC", "-V", "geometry=a4paper, margin=2cm"]
  abort "PDF 生成失败" unless system("pandoc", *prepared, *common, *pdf_options, "-o", pdf)
  abort "EPUB 生成失败" unless system("pandoc", *prepared, *common, "--epub-cover-image=assets/images/easypeasy.png", "-o", epub)
  abort "PDF 文件无效" unless File.file?(pdf) && File.binread(pdf, 5) == "%PDF-"
  abort "EPUB 文件无效" unless File.file?(epub) && File.binread(epub, 4) == "PK\x03\x04"

  unchanged = Dir.glob("_chapters/**/*.md").sort == chapters &&
    sources.all? { |path, content| File.read(path, encoding: "UTF-8") == content }
  abort "构建期间源文件发生变化，未更新电子书" unless unchanged

  FileUtils.mv(pdf, "easypeasy.pdf")
  FileUtils.mv(epub, "easypeasy.epub")
  dated_files.each do |path|
    updated = sources.fetch(path).sub(date_pattern, date_line)
    File.write(path, updated) unless updated == sources.fetch(path)
  end
end
