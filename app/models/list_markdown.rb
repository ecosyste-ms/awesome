module ListMarkdown
  RENDERER = Commonmarker.new(
    options: {
      extension: { table: true, autolink: true, strikethrough: true, tasklist: true, shortcodes: true, header_ids: "" },
      render: { hardbreaks: true, github_pre_lang: true, escaped_char_spans: true, width: 80 }
    }
  )
end
