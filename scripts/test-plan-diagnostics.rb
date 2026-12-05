#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Exercises plan-diagnostics.rb against a stubbed gh and temporary contracts.

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "time"
require "tmpdir"

PLANNER = File.expand_path("plan-diagnostics.rb", __dir__)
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

def service(name, owner, logs: true)
  diag = logs.nil? ? "" : "  diagnostics:\n    logs: #{logs}\n"
  "apiVersion: infra.nilx.one/v1\nkind: WorkloadContract\nmetadata:\n  name: #{name}\n  owner: #{owner}\nspec:\n#{diag}  runtime:\n    kind: container\n"
end

def server(name, workloads, state: nil)
  "apiVersion: infra.nilx.one/v1\nkind: ServerContract\nmetadata:\n  name: #{name}\nspec:\n#{state ? "  state: #{state}\n" : ''}  workloads:\n#{workloads.map { |w| "    - #{w}\n" }.join}"
end

def deployment(id, hours: 24, ref: "master", age: 60, payload: nil)
  { "id" => id, "ref" => ref, "created_at" => (NOW - age).iso8601, "payload" => payload || { "hours" => hours } }
end

def plan(contracts:, routes:, producer: nil)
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
    args += ["--producer", producer] if producer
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

PRODUCER = "example/app"
REQUESTS = "repos/#{PRODUCER}/deployments?environment=diagnostics%2Flogs"
RECORDED = "repos/aiaiaiai-org/infra/deployments?environment=diagnostics%2Fexample-app"
BASE = {
  "services/app-a.yaml" => service("app-a", PRODUCER),
  "services/app-b.yaml" => service("app-b", PRODUCER),
  "servers/edge.yaml" => server("edge", %w[app-a app-b])
}.freeze
ROUTES = { "repos/#{PRODUCER}" => { "default_branch" => "master" }, RECORDED => [] }.freeze

requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a fresh request from the default branch is planned once per server, with the producer's workloads",
      requests == [{ "request" => 11, "hours" => 24, "producer" => PRODUCER, "target" => "edge", "workloads" => %w[app-a app-b] }])

requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => [deployment(11)], RECORDED => [{ "payload" => { "request" => 11, "target" => "edge" } }]))
check("a request infra already recorded for that server is not planned again", requests.empty?)

invalid = [deployment(1, ref: "feature"), deployment(2, age: 7200), deployment(3, hours: 0), deployment(4, hours: 169),
           deployment(5, hours: "24"), deployment(6, payload: { "hours" => 24, "extra" => "x" }), deployment(7, payload: "24"),
           deployment(8, payload: {})]
requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => invalid))
check("branch, age, hours and payload shape are all enforced", requests.empty?)

multi = { "services/app-a.yaml" => service("app-a", PRODUCER), "servers/one.yaml" => server("one", %w[app-a]),
          "servers/two.yaml" => server("two", %w[app-a]) }
requests, = plan(contracts: multi, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a workload placed on two servers is never diagnosed", requests.empty?)

retired = { "services/app-a.yaml" => service("app-a", PRODUCER), "servers/old.yaml" => server("old", %w[app-a], state: "retired") }
requests, = plan(contracts: retired, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a retired server is never a target", requests.empty?)

optout = { "services/app-a.yaml" => service("app-a", PRODUCER, logs: nil), "services/app-b.yaml" => service("app-b", PRODUCER, logs: false),
           "servers/edge.yaml" => server("edge", %w[app-a app-b]) }
requests, calls = plan(contracts: optout, routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("a producer whose contracts do not opt in is neither read nor planned", requests.empty? && calls.empty?)

two = BASE.merge("services/other.yaml" => service("other", "example/other"), "servers/edge.yaml" => server("edge", %w[app-a app-b other]))
requests, = plan(contracts: two, routes: ROUTES.merge(REQUESTS => [deployment(11)],
                                                        "repos/example/other" => { "default_branch" => "main" },
                                                        "repos/example/other/deployments?environment=diagnostics%2Flogs" => [deployment(21, ref: "master")],
                                                        "repos/aiaiaiai-org/infra/deployments?environment=diagnostics%2Fexample-other" => []))
check("each producer reads only its own workloads and default branch",
      requests.map { |r| [r["producer"], r["workloads"]] } == [[PRODUCER, %w[app-a app-b]]])

requests, = plan(contracts: BASE, producer: "example/other", routes: ROUTES.merge(REQUESTS => [deployment(11)]))
check("--producer limits the plan", requests.empty?)

# GitHub lists deployments newest first.
many = (1..9).to_a.reverse.map { |id| deployment(id) }
requests, = plan(contracts: BASE, routes: ROUTES.merge(REQUESTS => many))
check("a run plans at most five requests, oldest first", requests.map { |r| r["request"] } == [1, 2, 3, 4, 5])

puts "Diagnostics planner: all cases passed"
