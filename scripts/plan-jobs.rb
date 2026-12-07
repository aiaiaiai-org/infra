#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Plans producer-requested jobs without any requester credential.
#
# A workload contract may declare `spec.jobs`: a fixed command inside its container, the values each
# argument may take, whether it reads input on stdin, and which repositories may ask for it. A
# requester asks by creating a GitHub deployment in its own repository, environment `jobs/run`,
# payload {"workload", "job", "arguments", "input"}, from its default branch. Creating one needs write
# access to the requester. Infra reads these public records with its own GITHUB_TOKEN and names no
# requester: who may ask for what is data in the reviewed contracts.
#
# A request is planned once: the planner skips the ones infra already recorded in its own
# `jobs/<requester>` environment, requests older than 12 hours, and anything that does not match a
# declared job exactly. The input itself is not planned: the runner reads it from the immutable
# request and checks it against the digest planned here.
#
# Usage: plan-jobs.rb [--requester OWNER/REPO] [--contracts DIR]
# Writes `requests` (JSON array) and `count` to $GITHUB_OUTPUT when set.

require "digest"
require "erb"
require "json"
require "open3"
require "time"
require "yaml"
require_relative "lib/producer_jobs"

ROOT = File.expand_path("..", __dir__)
REQUEST_ENVIRONMENT = "jobs/run"
# GitHub runs schedules best-effort, in practice hours apart, so a request waits up to 12 hours.
MAX_AGE_SECONDS = 12 * 3600
MAX_PER_RUN = 5
WORKLOAD = /\A[a-z0-9][a-z0-9-]*\z/
PAYLOAD_KEYS = %w[workload job arguments input].freeze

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

# Environment name that records infra's own answers for one requester.
def record_environment(requester)
  "jobs/#{requester.tr('/', '-').downcase}"
end

# { requester => { [workload, job] => { "target", "job" } } } for every well-formed job of a
# container workload on exactly one live server.
def offers(dir)
  placement = {}
  Dir.glob(File.join(dir, "servers", "*.yaml")).sort.each do |path|
    server = load_yaml(path)
    next unless server["kind"] == "ServerContract" && server.dig("spec", "state") != "retired"

    Array(server.dig("spec", "workloads")).each { |name| (placement[name] ||= []) << server.dig("metadata", "name") }
  end
  result = {}
  Dir.glob(File.join(dir, "services", "*.yaml")).sort.each do |path|
    contract = load_yaml(path)
    jobs = contract.dig("spec", "jobs")
    next unless contract["kind"] == "WorkloadContract" && jobs.is_a?(Hash)
    next unless [nil, "container"].include?(contract.dig("spec", "runtime", "kind"))

    name = contract.dig("metadata", "name")
    targets = placement.fetch(name, [])
    next unless name.to_s.match?(WORKLOAD) && targets.length == 1

    jobs.each do |job_name, job|
      next unless ProducerJobs.errors(job_name, job).empty?

      job["requesters"].each { |requester| (result[requester] ||= {})[[name, job_name]] = { "target" => targets.first, "job" => job } }
    end
  end
  result
end

# A request is only what the requester's workflow wrote on its default branch, recently, for a job
# its contract offers it, with exactly the declared arguments and input. Anything else is ignored.
def valid_request(deployment, default_branch, now, offered)
  payload = deployment["payload"]
  return nil unless payload.is_a?(Hash) && (payload.keys - PAYLOAD_KEYS).empty?
  return nil unless deployment["ref"] == default_branch
  return nil unless now - Time.parse(deployment.fetch("created_at")) <= MAX_AGE_SECONDS

  id = deployment["id"]
  offer = offered[[payload["workload"], payload["job"]]]
  return nil unless id.is_a?(Integer) && offer

  argv = ProducerJobs.argv(offer["job"], payload["arguments"]) or return nil
  return nil unless ProducerJobs.input_fits?(offer["job"], payload["input"])

  input = payload["input"]
  { "request" => id, "workload" => payload["workload"], "job" => payload["job"], "target" => offer["target"],
    "argv" => argv, "input_sha256" => input ? Digest::SHA256.hexdigest(input) : "" }
end

def recorded(requester)
  environment = ERB::Util.url_encode(record_environment(requester))
  gh_json("repos/#{ENV.fetch('GITHUB_REPOSITORY', 'aiaiaiai-org/infra')}/deployments?environment=#{environment}&per_page=100")
    .filter_map { |deployment| deployment.dig("payload", "request") if deployment["payload"].is_a?(Hash) }
end

def plan(dir, only, now)
  requests = []
  offers(dir).sort.each do |requester, offered|
    next if only && requester != only

    default_branch = gh_json("repos/#{requester}").fetch("default_branch")
    done = recorded(requester)
    deployments = gh_json("repos/#{requester}/deployments?environment=#{ERB::Util.url_encode(REQUEST_ENVIRONMENT)}&per_page=30")
    deployments.reverse_each do |deployment|
      request = valid_request(deployment, default_branch, now, offered) or next
      requests << request.merge("requester" => requester) unless done.include?(request["request"])
    end
  end
  requests.first(MAX_PER_RUN)
end

requests = plan(option("--contracts") || File.join(ROOT, "contracts"), option("--requester"), Time.now.utc)
puts JSON.pretty_generate(requests)
if (output = ENV["GITHUB_OUTPUT"])
  File.open(output, "a") do |file|
    file.puts("requests=#{JSON.generate(requests)}")
    file.puts("count=#{requests.length}")
  end
end
