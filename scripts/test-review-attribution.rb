#!/usr/bin/env ruby
# frozen_string_literal: true

# © 2026 aiaiaiai · aiaiaiai.org
# Test review-attribution semantics independent of reviewer identity.
require 'stringio'
require 'tmpdir'
require 'open3'
require 'rbconfig'
require_relative 'audit-review-attribution'

HEAD = 'a' * 40
OTHER = 'b' * 40

def review(body, commit: HEAD, original: nil, user: nil)
  { 'id' => 1, 'body' => body, 'commit_id' => commit,
    'original_commit_id' => original, 'user' => user }
end

def declaration(tool, sha = HEAD)
  "**Review by #{tool}**\n\nReviewed head: #{sha}.\n"
end

def check(name, actual, expected)
  abort "FAILED: #{name}: #{actual.inspect} != #{expected.inspect}" unless actual == expected
end

check 'ordinary review', classification(review('Good change.')), :unattributed
check 'no identity needed', classification(review(declaration('Arbitrary tool'))), :matching_claim
check 'any tool name', classification(review(declaration('New Reviewer'))), :matching_claim
check 'identity does not change result',
      classification(review(declaration('New Reviewer'), user: { 'login' => 'example-reviewer' })), :matching_claim
check 'unsigned inline', classification(review('Please clarify.')), :unattributed
check 'missing SHA', classification(review("**Review by Any Tool**\n\nNo SHA.")), :missing_sha
check 'short SHA', classification(review(declaration('Any Tool', HEAD[0, 7]))), :missing_sha
check 'wrong SHA', classification(review(declaration('Any Tool', OTHER))), :mismatched_sha
check 'no reference', classification(review(declaration('Any Tool'), commit: nil)), :missing_commit
check 'moved inline', classification(review(declaration('Any Tool'), commit: OTHER, original: HEAD)), :matching_claim
check 'wrong moved inline', classification(review(declaration('Any Tool', OTHER), commit: OTHER, original: HEAD)), :mismatched_sha

# A malformed claim is a reported finding, not a failed program or a code gate.
Dir.mktmpdir do |dir|
  reviews = File.join(dir, 'reviews.json')
  comments = File.join(dir, 'comments.json')
  File.write(reviews, JSON.generate([review('Unsigned'), review(declaration('Unregistered tool'))]))
  File.write(comments, JSON.generate([review(declaration('Another tool', OTHER))]))
  out, status = Open3.capture2e(RbConfig.ruby, File.join(__dir__, 'audit-review-attribution.rb'),
                                '--reviews', reviews, '--comments', comments)
  check 'advisory process exit', status.success?, true
  check 'matching claim reported', out.include?('1 matching declarations'), true
  check 'unattributed reported', out.include?('1 unattributed'), true
  check 'mismatch reported', out.include?('1 metadata findings'), true
  check 'no claim of authentication', out.include?('not authorship or independent approval'), true
end
puts 'Review attribution tests passed'
