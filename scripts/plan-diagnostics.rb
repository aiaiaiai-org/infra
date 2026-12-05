#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Plans producer-requested, read-only log summaries without any producer credential.
#
# A producer asks by creating a GitHub deployment in its own repository, environment
# `diagnostics/logs`, with payload {"hours": N}, from its default branch. Creating one needs write
# access to the producer. Infra reads these public records with its own GITHUB_TOKEN, so the
# producer holds no credential for infra and infra names no producer: a workload takes part only
# when its contract says `spec.diagnostics.logs: true`, and only for its own metadata.owner.
#
# A request is planned once per server: the planner skips the ones infra already recorded in its own
# `diagnostics/<producer>` environment, requests older than an hour, and anything malformed.
#
# Usage: plan-diagnostics.rb [--producer OWNER/REPO] [--contracts DIR]
# Writes `requests` (JSON array) and `count` to $GITHUB_OUTPUT when set.

require "erb"
require "json"
require "open3"
require "time"
require "yaml"

ROOT = File.expand_path("..", __dir__)
REQUEST_ENVIRONMENT = "diagnostics/logs"
MAX_AGE_SECONDS = 3600
MAX_HOURS = 168
MAX_PER_RUN = 5
REPOSITORY = %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}
WORKLOAD = /\A[a-z0-9][a-z0-9-]*\z/

def option(name)
  index = ARGV.index(name)
  index && ARGV.fetch(index + 1)
end

def gh_json(path)
  out, err, status = Open3.capture3("gh", "api", path)
  abort("gh api #{path} failed: #{err.strip}") unless status.success?
  JSON.parse(out)
end

def load_yaml(path)
  YAML.safe_load(File.read(path), permitted_classes: [], aliases: false)
end

# Environment name that records infra's own answers for one producer.
def record_environment(producer)
  "diagnostics/#{producer.tr('/', '-').downcase}"
end

# { producer => { target => [workloads] } } for every workload that opts in on a live server.
def participants(dir)
  placement = {}
  Dir.glob(File.join(dir, "servers", "*.yaml")).sort.each do |path|
    server = load_yaml(path)
    next unless server["kind"] == "ServerContract" && server.dig("spec", "state") != "retired"

    Array(server.dig("spec", "workloads")).each { |name| (placement[name] ||= []) << server.dig("metadata", "name") }
  end
  result = {}
  Dir.glob(File.join(dir, "services", "*.yaml")).sort.each do |path|
    contract = load_yaml(path)
    next unless contract["kind"] == "WorkloadContract" && contract.dig("spec", "diagnostics", "logs") == true

    name = contract.dig("metadata", "name")
    producer = contract.dig("metadata", "owner")
    targets = placement.fetch(name, [])
    next unless name.to_s.match?(WORKLOAD) && producer.to_s.match?(REPOSITORY) && targets.length == 1

    ((result[producer] ||= {})[targets.first] ||= []) << name
  end
  result
end

# A request is only what the producer's workflow wrote on its default branch, recently, in exactly
# the documented shape. Anything else is ignored rather than guessed at.
def valid_request(deployment, default_branch, now)
  payload = deployment["payload"]
  return nil unless payload.is_a?(Hash) && payload.keys == ["hours"]

  hours = payload["hours"]
  return nil unless hours.is_a?(Integer) && hours.between?(1, MAX_HOURS)
  return nil unless deployment["ref"] == default_branch
  return nil unless now - Time.parse(deployment.fetch("created_at")) <= MAX_AGE_SECONDS

  id = deployment["id"]
  id.is_a?(Integer) ? { "request" => id, "hours" => hours } : nil
end

def recorded(producer)
  environment = ERB::Util.url_encode(record_environment(producer))
  gh_json("repos/#{ENV.fetch('GITHUB_REPOSITORY', 'aiaiaiai-org/infra')}/deployments?environment=#{environment}&per_page=100")
    .filter_map { |deployment| p = deployment["payload"]; "#{p['request']}:#{p['target']}" if p.is_a?(Hash) }
end

def plan(dir, only, now)
  requests = []
  participants(dir).sort.each do |producer, targets|
    next if only && producer != only

    default_branch = gh_json("repos/#{producer}").fetch("default_branch")
    done = recorded(producer)
    deployments = gh_json("repos/#{producer}/deployments?environment=#{ERB::Util.url_encode(REQUEST_ENVIRONMENT)}&per_page=30")
    deployments.reverse_each do |deployment|
      request = valid_request(deployment, default_branch, now) or next
      targets.sort.each do |target, workloads|
        next if done.include?("#{request['request']}:#{target}")

        requests << request.merge("producer" => producer, "target" => target, "workloads" => workloads.sort)
      end
    end
  end
  requests.first(MAX_PER_RUN)
end

requests = plan(option("--contracts") || File.join(ROOT, "contracts"), option("--producer"), Time.now.utc)
puts JSON.pretty_generate(requests)
if (output = ENV["GITHUB_OUTPUT"])
  File.open(output, "a") do |file|
    file.puts("requests=#{JSON.generate(requests)}")
    file.puts("count=#{requests.length}")
  end
end
