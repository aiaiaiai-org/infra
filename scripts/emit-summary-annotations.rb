#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Prints the counts summary as GitHub `notice` annotations, one per container section, so a producer
# can read them back through the public check-run annotations API without any credential for infra.
# GitHub keeps at most ten notices per step: sections past the ninth share the last one.
#
# Usage: emit-summary-annotations.rb REQUEST SUMMARY_FILE

MAX_NOTICES = 10

request, path = ARGV
abort("usage: emit-summary-annotations.rb REQUEST SUMMARY_FILE") unless request.to_s.match?(/\A[0-9]{1,18}\z/) && path

def escape(text)
  text.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
end

sections = File.read(path).split(/^(?=## )/).map(&:strip).reject(&:empty?)
sections = sections.first(MAX_NOTICES - 1) + [sections.drop(MAX_NOTICES - 1).join("\n\n")] if sections.length > MAX_NOTICES
sections.each_with_index do |section, index|
  title = section[/\A## ([a-z0-9][a-z0-9-]*)/, 1] || "window"
  puts "::notice title=#{escape("diagnostics request=#{request} part=#{index + 1} #{title}")}::#{escape(section)}"
end
