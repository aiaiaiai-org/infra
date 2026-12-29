#!/usr/bin/env ruby
# frozen_string_literal: true

# © 2026 aiaiaiai · aiaiaiai.org
# Advisory report: inspect declared review attribution without authenticating
# reviewers or limiting who may review. Never print untrusted review bodies.
# Usage: REPO=owner/name PR_NUMBER=N ruby scripts/audit-review-attribution.rb
# Test fixture mode: --reviews FILE --comments FILE

require 'json'
require 'open3'

SIGNED = /\A\s*\*\*Review by ([^*\n]+?)\*\*/
SHA = /\b[0-9a-f]{40}\b/

# A comment may move to the latest head; its original commit is authoritative.
def made_on(item)
  item['original_commit_id'] || item['commit_id']
end

def classification(item)
  body = item['body'].to_s
  signature = body.match(SIGNED)
  return :unattributed unless signature && !signature[1].strip.empty?

  shas = body.scan(SHA)
  return :missing_sha if shas.empty?

  reviewed = made_on(item)
  return :missing_commit unless reviewed.is_a?(String) && reviewed.match?(/\A[0-9a-f]{40}\z/)
  return :mismatched_sha unless shas.include?(reviewed)

  :matching_claim
end

def audit(items)
  counts = Hash.new(0)
  items.each do |item|
    result = classification(item)
    counts[result] += 1
    next if %i[unattributed matching_claim].include?(result)

    id = item['id'].to_s.match?(/\A\d+\z/) ? item['id'] : 'unknown'
    warn "::warning::Review item #{id}: #{result}"
  end
  puts "Review attribution: #{items.length} items; #{counts[:matching_claim]} matching declarations; " \
       "#{counts[:unattributed]} unattributed; " \
       "#{counts[:missing_sha] + counts[:missing_commit] + counts[:mismatched_sha]} metadata findings."
  puts 'Matching declarations establish format and revision only, not authorship or independent approval.'
  counts
end

def api(path)
  out, status = Open3.capture2('gh', 'api', '--paginate', '--slurp', path)
  abort "Could not read review metadata" unless status.success?

  JSON.parse(out).flatten
end

if $PROGRAM_NAME == __FILE__
  args = ARGV.each_slice(2).to_h
  items = if args['--reviews']
            JSON.parse(File.read(args.fetch('--reviews'))) + JSON.parse(File.read(args.fetch('--comments')))
          else
            repo = ENV.fetch('REPO')
            pr = ENV.fetch('PR_NUMBER')
            abort 'Invalid repository or PR number' unless repo.match?(%r{\A[\w.-]+/[\w.-]+\z}) && pr.match?(/\A\d+\z/)

            api("repos/#{repo}/pulls/#{pr}/reviews") + api("repos/#{repo}/pulls/#{pr}/comments")
          end
  audit(items)
end
