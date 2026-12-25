#!/usr/bin/env ruby
# frozen_string_literal: true

# © 2026 aiaiaiai · aiaiaiai.org
# Exercises check-shared-sync.rb against throwaway canonical and consumer trees.
# Shared file: keep it identical to the canonical source (scripts/check-shared-sync.rb).

require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

Encoding.default_external = Encoding::UTF_8

ROOT = File.expand_path('..', __dir__)
CHECKER = File.join(ROOT, 'scripts/check-shared-sync.rb')
FILES = %w[
  scripts/check-commit-attribution.rb
  scripts/test-commit-attribution.rb
  scripts/check-shared-sync.rb
  scripts/test-shared-sync.rb
].freeze
AGENTS = "# AGENTS.md\n\nShared rule.\n\nAnother shared rule.\n"
IMPORTS = "@AGENTS.md\n@REPOSITORY.md\n"
PIN = "source: example/canonical\n"

def tree(dir, changes)
  FILES.each do |path|
    FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
    FileUtils.cp(File.join(ROOT, path), File.join(dir, path))
  end
  FileUtils.mkdir_p(File.join(dir, '.github'))
  files = { 'AGENTS.md' => AGENTS, 'CLAUDE.md' => IMPORTS, 'REPOSITORY.md' => dir,
            '.github/shared-sync.yml' => PIN }
  files.merge(changes).each do |path, content|
    file = File.join(dir, path)
    content ? File.binwrite(file, content) : FileUtils.rm_f(file)
  end
end

def check(name, local: {}, source: {}, mode: :compare, error: nil)
  Dir.mktmpdir do |dir|
    canonical = File.join(dir, 'canonical')
    consumer = File.join(dir, 'consumer')
    tree(canonical, source)
    tree(consumer, local)
    repo = mode == :self ? 'example/canonical' : 'example/consumer'
    args = mode == :compare ? ['--source-dir', canonical] : []
    out, status = Open3.capture2e({ 'GITHUB_REPOSITORY' => repo }, RbConfig.ruby, CHECKER, *args, chdir: consumer)
    valid = error ? status.exitstatus == 1 && out.include?(error) : status.success?
    abort "#{name}: expected #{error || 'success'}, got #{out}" unless valid
  end
end

check('different local rules')
check('optional local rules', local: { 'REPOSITORY.md' => nil })
check('canonical without pin', mode: :self)
check('missing pin', mode: :pin, error: 'ref must be a full commit SHA')
check('short pin', mode: :pin, local: { '.github/shared-sync.yml' => "#{PIN}ref: abc123\n" },
      error: 'ref must be a full commit SHA')
script = FILES.first
check('script notice', local: { script => "# © example\n#{File.read(File.join(ROOT, script))}" })
check('script drift', local: { script => "changed\n" }, error: "#{script}: shared content differs")

[AGENTS.chomp, AGENTS.gsub("\n", "\r\n"), AGENTS.sub('rule.', 'rule. '), "#{AGENTS}\n",
 "#{AGENTS}<!-- © example -->\n", "#{AGENTS}Local rule.\n"].each do |rules|
  check("changed rules #{rules.inspect}", local: { 'AGENTS.md' => rules }, error: 'AGENTS.md: shared content differs')
end

def reject_in_each_tree(path, content, reason)
  change = { path => content }
  name = "#{path} #{content.inspect}"
  check("consumer #{name}", local: change, error: reason)
  check("source #{name}", source: change, error: reason)
  check("canonical self #{name}", local: change, mode: :self, error: reason)
end

['AGENTS.md', 'CLAUDE.md', *FILES].each { |path| reject_in_each_tree(path, nil, "#{path}: missing") }
reject_in_each_tree('AGENTS.md', " \n", 'AGENTS.md: empty')
['<!-- project-specific -->', '<!-- /project-specific -->',
 "<!-- project-specific -->\nLocal rule.\n<!-- /project-specific -->",
 '<!-- PROJECT-SPECIFIC -->'].each do |marker|
  reject_in_each_tree('AGENTS.md', "#{AGENTS}#{marker}\n", 'move project-specific blocks')
end
['', "@AGENTS.md\n", "@REPOSITORY.md\n@AGENTS.md\n", "#{IMPORTS}Extra\n", IMPORTS.chomp,
 "#{IMPORTS}\n", IMPORTS.gsub("\n", "\r\n"), " #{IMPORTS}"].each do |entry|
  reject_in_each_tree('CLAUDE.md', entry, 'CLAUDE.md: expected exactly')
end
puts 'Shared sync checker: all cases passed'
