#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Exercises plan-jobs.rb against a stubbed gh and temporary contracts.

require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "time"
require "tmpdir"
require "yaml"
require_relative "lib/producer_jobs"

PLANNER = File.expand_path("plan-jobs.rb", __dir__)
NOW = Time.now.utc

GH_STUB = "#!#{RbConfig.ruby}\n" + <<~'RUBY'
  require "json"
  path = ARGV.fetch(1)
  routes = JSON.parse(File.read(ENV.fetch("STUB_STATE")))
  File.open(ENV.fetch("STUB_LOG"), "a") { |f| f.puts(path) }
  key = routes.keys.find { |route| path == route || path.start_with?("#{route}&") || path.start_with?("#{route}?") }
  abort("unexpected gh api #{path}") unless key
  puts JSON.generate(routes.fetch(key))
RUBY

REQUESTER = "example/lab"
JOB = {
  "command" => %w[bin/send --send],
  "arguments" => { "audience" => %w[admins everyone] },
  "input" => { "maxBytes" => 64 },
  "requesters" => [REQUESTER]
}.freeze

def service(name, owner: "example/app", jobs: { "notify" => JOB }, kind: "container")
  YAML.dump({ "apiVersion" => "infra.nilx.one/v1", "kind" => "WorkloadContract",
              "metadata" => { "name" => name, "owner" => owner },
              "spec" => { "jobs" => jobs, "runtime" => { "kind" => kind } } })
end

def server(name, workloads, state: nil)
  spec = { "workloads" => workloads }
  spec["state"] = state if state
  YAML.dump({ "apiVersion" => "infra.nilx.one/v1", "kind" => "ServerContract", "metadata" => { "name" => name }, "spec" => spec })
end

def payload(**overrides)
  { "workload" => "app", "job" => "notify", "arguments" => { "audience" => "admins" }, "input" => '{"a":1}' }.merge(overrides.transform_keys(&:to_s))
end

def deployment(id, ref: "master", age: 60, payload: payload())
  { "id" => id, "ref" => ref, "created_at" => (NOW - age).iso8601, "payload" => payload }
end

def plan(contracts:, routes:, requester: nil)
  Dir.mktmpdir do |dir|
    contracts.each do |relative, body|
      path = File.join(dir, "contracts", relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, body)
    end
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), GH_STUB)
    FileUtils.chmod(0o755, File.join(bin, "gh"))
    state = File.join(dir, "state.json")
    File.write(state, JSON.generate(routes))
    log = File.join(dir, "gh.log")
    args = ["--contracts", File.join(dir, "contracts")]
    args += ["--requester", requester] if requester
    out, err, status = Open3.capture3({ "PATH" => "#{bin}:#{ENV['PATH']}", "STUB_STATE" => state, "STUB_LOG" => log,
                                         "GITHUB_REPOSITORY" => "aiaiaiai-org/infra" }, RbConfig.ruby, PLANNER, *args)
    abort("planner failed: #{err}") unless status.success?
    [JSON.parse(out), File.exist?(log) ? File.read(log).lines.map(&:strip) : []]
  end
end

def check(label, condition)
  abort("FAIL: #{label}") unless condition
  puts "ok: #{label}"
end

REQUESTS = "repos/#{REQUESTER}/deployments?environment=jobs%2Frun"
RECORDED = "repos/aiaiaiai-org/infra/deployments?environment=jobs%2Fexample-lab"
BASE = { "services/app.yaml" => service("app"), "servers/edge.yaml" => server("edge", %w[app]) }.freeze
ROUTES = { "repos/#{REQUESTER}" => { "default_branch" => "master" }, RECORDED => [] }.freeze

requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a fresh request for an offered job becomes the contract's command with its arguments and the input digest",
      requests == [{ "request" => 11, "workload" => "app", "job" => "notify", "target" => "edge",
                     "argv" => %w[bin/send --send --audience admins],
                     "input_sha256" => Digest::SHA256.hexdigest('{"a":1}'), "requester" => REQUESTER }])

requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => [deployment(11, age: 11 * 3600)]))
check("a request waits for a late relay run up to 12 hours", requests.map { |r| r["request"] } == [11])

requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => [deployment(11)], RECORDED => [{ "payload" => { "request" => 11 } }]))
check("a request infra already recorded is not planned again", requests.empty?)

invalid = [
  deployment(1, ref: "feature"), deployment(2, age: 13 * 3600),
  deployment(3, payload: payload(arguments: { "audience" => "anyone" })),
  deployment(4, payload: payload(arguments: { "audience" => "admins", "extra" => "x" })),
  deployment(5, payload: payload(arguments: {})),
  deployment(6, payload: payload.reject { |k, _| k == "arguments" }),
  deployment(7, payload: payload(input: "x" * 65)),
  deployment(8, payload: payload.reject { |k, _| k == "input" }),
  deployment(9, payload: payload(input: { "a" => 1 })),
  deployment(10, payload: payload(workload: "other")),
  deployment(12, payload: payload(job: "other")),
  deployment(13, payload: payload.merge("command" => "rm")),
  deployment(14, payload: "notify"),
  deployment(15, payload: payload(arguments: { "audience" => "admins; rm -rf /" }))
]
requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => invalid))
check("branch, age, job, arguments, input and payload shape are all enforced", requests.empty?)

bare = { "command" => %w[bin/ping], "requesters" => [REQUESTER] }
requests, = plan(contracts: { "services/app.yaml" => service("app", jobs: { "ping" => bare }), "servers/edge.yaml" => server("edge", %w[app]) },
                 routes: ROUTES.merge(REQUESTS => [deployment(1, payload: { "workload" => "app", "job" => "ping" }),
                                                   deployment(2, payload: { "workload" => "app", "job" => "ping", "input" => "x" })]))
check("a job without arguments or input runs its bare command and refuses input",
      requests.map { |r| [r["request"], r["argv"], r["input_sha256"]] } == [[1, %w[bin/ping], ""]])

stranger = { "services/app.yaml" => service("app", jobs: { "notify" => JOB.merge("requesters" => ["example/other"]) }),
             "servers/edge.yaml" => server("edge", %w[app]) }
requests, calls = plan(contracts: stranger, routes: ROUTES.merge(REQUESTS => [deployment(11)],
                                                                   "repos/example/other" => { "default_branch" => "master" },
                                                                   "repos/example/other/deployments?environment=jobs%2Frun" => [],
                                                                   "repos/aiaiaiai-org/infra/deployments?environment=jobs%2Fexample-other" => []))
check("a repository the contract does not name is never read or planned", requests.empty? && calls.none? { |c| c.include?(REQUESTER) })

malformed = { "services/app.yaml" => service("app", jobs: { "notify" => JOB.merge("command" => ["bin/send", "a b"]) }),
              "servers/edge.yaml" => server("edge", %w[app]) }
requests, calls = plan(contracts: malformed, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a malformed job declaration is skipped", requests.empty? && calls.empty?)

multi = { "services/app.yaml" => service("app"), "servers/one.yaml" => server("one", %w[app]), "servers/two.yaml" => server("two", %w[app]) }
requests, = plan(contracts: multi, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a workload placed on two servers never runs a job", requests.empty?)

retired = { "services/app.yaml" => service("app"), "servers/old.yaml" => server("old", %w[app], state: "retired") }
requests, = plan(contracts: retired, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a retired server is never a target", requests.empty?)

host = { "services/app.yaml" => service("app", kind: "systemd-release"), "servers/edge.yaml" => server("edge", %w[app]) }
requests, = plan(contracts: host, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("only container workloads run jobs", requests.empty?)

requests, = plan(contracts: BASE, requester: "example/other", routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("--requester limits the plan", requests.empty?)

# GitHub lists deployments newest first.
many = (1..9).to_a.reverse.map { |id| deployment(id) }
requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => many))
check("a run plans at most five requests, oldest first", requests.map { |r| r["request"] } == [1, 2, 3, 4, 5])

# The declaration shape validate-contracts.rb enforces.
check("a full declaration is well formed", ProducerJobs.errors("notify", JOB).empty?)
check("a bare command with a requester is well formed", ProducerJobs.errors("ping", { "command" => %w[bin/ping], "requesters" => [REQUESTER] }).empty?)
[
  ["Notify", JOB], ["notify", "bin/send"], ["notify", JOB.merge("shell" => true)],
  ["notify", JOB.merge("command" => [])], ["notify", JOB.merge("command" => ["bin/send $(id)"])], ["notify", JOB.merge("command" => ["--send"])],
  ["notify", JOB.merge("arguments" => {})], ["notify", JOB.merge("arguments" => { "Audience" => %w[a] })],
  ["notify", JOB.merge("arguments" => { "audience" => %w[a a] })], ["notify", JOB.merge("arguments" => { "audience" => %w[-a] })],
  ["notify", JOB.merge("input" => { "maxBytes" => 0 })], ["notify", JOB.merge("input" => { "maxBytes" => 40_000 })],
  ["notify", JOB.merge("input" => true)], ["notify", JOB.merge("requesters" => [])], ["notify", JOB.merge("requesters" => ["lab"])],
  ["notify", JOB.reject { |k, _| k == "requesters" }]
].each do |name, job|
  check("declaration refused: #{name} #{job.inspect[0, 60]}", !ProducerJobs.errors(name, job).empty?)
end

puts "Jobs planner: all cases passed"
