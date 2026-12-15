#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Exercises plan-deliveries.rb against stubbed gh and docker commands.

require "fileutils"
require "json"
require "digest"
require "yaml"
require "open3"
require "rbconfig"
require "tmpdir"

PLANNER = File.expand_path("plan-deliveries.rb", __dir__)
SHA = "a" * 40
DIGEST = "sha256:#{'b' * 64}"
IMAGE = "ghcr.io/example/site"
IMAGE_REF = "#{IMAGE}@#{DIGEST}"
CONTRACT = <<~YAML
  apiVersion: infra.nilx.one/v1
  kind: WorkloadContract
  metadata:
    name: example-site
    owner: example/site
  spec:
    delivery:
      image: #{IMAGE}
      branch: master
      signerWorkflow: .github/workflows/publish.yml
YAML
# A manual producer is excluded from an unfiltered/scheduled reconcile, even with --force.
MANUAL_CONTRACT = CONTRACT.sub("    signerWorkflow: .github/workflows/publish.yml\n",
                               "    signerWorkflow: .github/workflows/publish.yml\n    mode: manual\n")
abort("MANUAL_CONTRACT fixture did not apply") if MANUAL_CONTRACT == CONTRACT

ENVELOPE_DIGEST = "sha256:#{'e' * 64}"
SECRETS_REF = "#{IMAGE}@#{ENVELOPE_DIGEST}"
# A workload that names secrets gets them only in the producer's envelope.
SECRET_CONTRACT = CONTRACT.sub("\nspec:\n", "\nspec:\n  runtime:\n    kind: container\n    secrets:\n      - TOKEN=EXAMPLE_TOKEN\n")
abort("SECRET_CONTRACT fixture did not apply") if SECRET_CONTRACT == CONTRACT

# A workload whose prepareEnv consumes the producer's envelope lists the names in delivery.envelope.
ENVELOPE_CONTRACT = CONTRACT.sub("    signerWorkflow: .github/workflows/publish.yml\n", "    signerWorkflow: .github/workflows/publish.yml\n    envelope:\n      - TOKEN\n")
abort("ENVELOPE_CONTRACT fixture did not apply") if ENVELOPE_CONTRACT == CONTRACT

# Stubs read the scenario from $STUB_STATE and log their arguments.
GH_STUB = "#!#{RbConfig.ruby}\n" + <<~'RUBY'
  require "json"
  require "uri"
  state = JSON.parse(File.read(ENV.fetch("STUB_STATE")))
  File.open(ENV.fetch("STUB_LOG"), "a") { |f| f.puts(ARGV.join(" ")) }
  if ARGV[0] == "attestation"
    exit(state.fetch("attested") ? 0 : 1)
  end
  path = ARGV.fetch(1)
  if path.start_with?("repos/example/site/commits/")
    puts JSON.generate("sha" => state.fetch("head"))
  elsif path.include?("/statuses")
    record = state["records"]&.values&.find { |item| path.include?("/deployments/#{item.fetch('id')}/statuses") }
    current = state["records"] ? record&.fetch("state") : state["last_state"]
    puts JSON.generate(current ? [{ "state" => current }] : [])
  elsif path.include?("/deployments?")
    if state["records"]
      name = URI.decode_www_form(path.split("?", 2).last).to_h.fetch("environment").delete_prefix("delivery/")
      record = state["records"][name]
      puts JSON.generate(record ? [{ "id" => record.fetch("id"), "payload" => record.fetch("payload") }] : [])
      exit 0
    end
    last = state["last_image"]
    payload = { "image" => last }
    payload["secrets"] = state["last_secrets"] if state["last_secrets"]
    puts JSON.generate(last ? [{ "id" => 7, "payload" => payload }] : [])
  else
    warn "unexpected gh api #{path}"
    exit 1
  end
RUBY
DOCKER_STUB = "#!#{RbConfig.ruby}\n" + <<~'RUBY'
  require "json"
  state = JSON.parse(File.read(ENV.fetch("STUB_STATE")))
  File.open(ENV.fetch("STUB_LOG"), "a") { |f| f.puts("docker #{ARGV.join(' ')}") }
  if ARGV[3].end_with?(".secrets")
    if state["envelope"]
      puts JSON.generate("digest" => state.fetch("envelope"))
    else
      warn "ERROR: #{ARGV[3]}: not found"
      exit 1
    end
  elsif state["published"]
    puts JSON.generate("digest" => state.fetch("digest"))
  else
    warn "ERROR: #{ARGV[3]}: not found"
    exit 1
  end
RUBY

RETIRED_SERVER = <<~YAML
  apiVersion: infra.nilx.one/v1
  kind: ServerContract
  metadata:
    name: gone-1
    owner: aiaiaiai-org/infra
  spec:
    state: retired
    workloads:
      - example-site
YAML

def plan(state, *args)
  contract = state.delete("contract") || CONTRACT
  extra_contracts = state.delete("extra_contracts") || {}
  server = state.delete("server")
  Dir.mktmpdir do |dir|
    bin = File.join(dir, "bin")
    contracts = File.join(dir, "contracts")
    FileUtils.mkdir_p([bin, contracts])
    { "gh" => GH_STUB, "docker" => DOCKER_STUB }.each do |name, body|
      File.write(File.join(bin, name), body)
      File.chmod(0o755, File.join(bin, name))
    end
    File.write(File.join(contracts, "example-site.yaml"), contract)
    extra_contracts.each { |name, content| File.write(File.join(contracts, "#{name}.yaml"), content) }
    servers = File.join(dir, "servers")
    FileUtils.mkdir_p(servers)
    File.write(File.join(servers, "gone-1.yaml"), server) if server
    File.write(File.join(dir, "state.json"), JSON.generate({ "head" => SHA, "digest" => DIGEST }.merge(state)))
    output = File.join(dir, "output")
    env = {
      "PATH" => "#{bin}:#{ENV.fetch('PATH')}",
      "STUB_STATE" => File.join(dir, "state.json"),
      "STUB_LOG" => File.join(dir, "gh.log"),
      "GITHUB_REPOSITORY" => "example/infra",
      "GITHUB_OUTPUT" => output,
      "GITHUB_STEP_SUMMARY" => File.join(dir, "summary")
    }
    log, status = Open3.capture2e(env, RbConfig.ruby, PLANNER, "--contracts", contracts, "--servers", servers, *args)
    outputs = File.exist?(output) ? File.read(output).lines.to_h { |line| line.chomp.split("=", 2) } : {}
    calls = File.exist?(env["STUB_LOG"]) ? File.read(env["STUB_LOG"]) : ""
    { ok: status.success?, count: outputs["count"]&.to_i, deliveries: JSON.parse(outputs["deliveries"] || "[]"), log: log, calls: calls }
  end
end

def expect(name, result, ok:, count: nil)
  return if result[:ok] == ok && (count.nil? || result[:count] == count)

  abort("#{name}: expected ok=#{ok} count=#{count.inspect}, got ok=#{result[:ok]} count=#{result[:count].inspect}\n#{result[:log]}")
end

attested = { "published" => true, "attested" => true }

first = plan(attested)
expect("first delivery", first, ok: true, count: 1)
abort("first delivery: wrong entry #{first[:deliveries]}") unless
  first[:deliveries] == [{ "workload" => "example-site", "image" => IMAGE_REF, "source_sha" => SHA }]
verify = first[:calls].lines.find { |line| line.start_with?("attestation verify") }.to_s
%W[oci://#{IMAGE_REF} --repo\ example/site --signer-workflow\ example/site/.github/workflows/publish.yml
   --source-ref\ refs/heads/master --source-digest\ #{SHA} --deny-self-hosted-runners].each do |part|
  abort("first delivery: attestation verify lacks #{part}: #{verify}") unless verify.include?(part)
end

expect("up to date", plan(attested.merge("last_image" => IMAGE_REF, "last_state" => "success")), ok: true, count: 0)
expect("new image", plan(attested.merge("last_image" => "#{IMAGE}@sha256:#{'c' * 64}", "last_state" => "success")), ok: true, count: 1)
expect("in flight", plan(attested.merge("last_image" => IMAGE_REF, "last_state" => "in_progress")), ok: true, count: 0)
expect("failed, no retry", plan(attested.merge("last_image" => IMAGE_REF, "last_state" => "failure")), ok: true, count: 0)
expect("failed, forced", plan(attested.merge("last_image" => IMAGE_REF, "last_state" => "failure"), "--force"), ok: true, count: 1)
expect("not published yet", plan("published" => false, "attested" => true), ok: true, count: 0)
expect("provenance mismatch", plan("published" => true, "attested" => false), ok: false)
expect("unknown workload", plan(attested, "--workload", "missing"), ok: false)
expect("workload filter", plan(attested, "--workload", "example-site"), ok: true, count: 1)
expect("manual excludes scheduled", plan(attested.merge("contract" => MANUAL_CONTRACT)), ok: true, count: 0)
expect("manual excludes forced all", plan(attested.merge("contract" => MANUAL_CONTRACT), "--force"), ok: true, count: 0)
expect("manual explicit dispatch", plan(attested.merge("contract" => MANUAL_CONTRACT), "--workload", "example-site"), ok: true, count: 1)
expect("manual explicit forced", plan(attested.merge("contract" => MANUAL_CONTRACT), "--workload", "example-site", "--force"), ok: true, count: 1)
sealed = attested.merge("envelope" => ENVELOPE_DIGEST)
with_secrets = plan(sealed.merge("contract" => SECRET_CONTRACT))
expect("secret envelope", with_secrets, ok: true, count: 1)
abort("secret envelope: wrong entry #{with_secrets[:deliveries]}") unless
  with_secrets[:deliveries] == [{ "workload" => "example-site", "image" => IMAGE_REF, "source_sha" => SHA, "secrets" => SECRETS_REF }]
abort("secret envelope: envelope provenance not verified") unless
  with_secrets[:calls].lines.any? { |line| line.start_with?("attestation verify oci://#{SECRETS_REF}") && line.include?("--source-digest #{SHA}") }
expect("secret envelope not published", plan(attested.merge("contract" => SECRET_CONTRACT)), ok: true, count: 0)
expect("secret envelope unchanged", plan(sealed.merge("last_image" => IMAGE_REF, "last_secrets" => SECRETS_REF, "last_state" => "success").merge("contract" => SECRET_CONTRACT)), ok: true, count: 0)
expect("secret envelope rotated", plan(sealed.merge("last_image" => IMAGE_REF, "last_secrets" => "#{IMAGE}@sha256:#{'f' * 64}", "last_state" => "success").merge("contract" => SECRET_CONTRACT)), ok: true, count: 1)
expect("no envelope without secrets", plan(sealed), ok: true, count: 1)
abort("no envelope without secrets: entry carries secrets") if plan(sealed)[:deliveries].first.key?("secrets")
with_envelope = plan(sealed.merge("contract" => ENVELOPE_CONTRACT))
expect("delivery.envelope", with_envelope, ok: true, count: 1)
abort("delivery.envelope: wrong entry #{with_envelope[:deliveries]}") unless
  with_envelope[:deliveries] == [{ "workload" => "example-site", "image" => IMAGE_REF, "source_sha" => SHA, "secrets" => SECRETS_REF }]
abort("delivery.envelope: envelope provenance not verified") unless
  with_envelope[:calls].lines.any? { |line| line.start_with?("attestation verify oci://#{SECRETS_REF}") && line.include?("--source-digest #{SHA}") }
expect("delivery.envelope not published", plan(attested.merge("contract" => ENVELOPE_CONTRACT)), ok: true, count: 0)
expect("delivery.envelope unchanged", plan(sealed.merge("last_image" => IMAGE_REF, "last_secrets" => SECRETS_REF, "last_state" => "success").merge("contract" => ENVELOPE_CONTRACT)), ok: true, count: 0)
retired = plan(attested.merge("server" => RETIRED_SERVER))
expect("retired server", retired, ok: true, count: 0)
abort("retired server: the producer was still queried\n#{retired[:calls]}") unless retired[:calls].empty?
abort("retired server: no notice\n#{retired[:log]}") unless retired[:log].include?("placed on retired server gone-1; not delivered")
expect("retired server, forced", plan(attested.merge("server" => RETIRED_SERVER), "--force"), ok: true, count: 0)
expect("retired server, named", plan(attested.merge("server" => RETIRED_SERVER), "--workload", "example-site"), ok: true, count: 0)
# Production consumers share a signed image tag, but inherit only the current Core envelope.
# The order comes from each real contract's delivery.after, not from the planner.
def real_after(name)
  path = File.expand_path("../contracts/services/#{name}.yaml", __dir__)
  Array(YAML.safe_load(File.read(path)).dig("spec", "delivery", "after"))
end

def market_contract(name, inherited: false, production: false)
  text = CONTRACT.sub("name: example-site", "name: #{name}")
  text = text.sub("    signerWorkflow: .github/workflows/publish.yml\n", "    signerWorkflow: .github/workflows/publish.yml\n    tagPrefix: production-\n") if production
  after = real_after(name)
  unless after.empty?
    text = text.sub("    signerWorkflow: .github/workflows/publish.yml\n",
                    "    signerWorkflow: .github/workflows/publish.yml\n    after:\n#{after.map { |entry| "      - #{entry}\n" }.join}")
  end
  text = text.sub("\nspec:\n", "\nspec:\n  runtime:\n    secretsFrom: market-api-production\n    secrets:\n      - TOKEN=EXAMPLE_TOKEN\n") if inherited
  text
end

def record(id, sha: SHA, state: "success", secrets: SECRETS_REF)
  { "id" => id, "state" => state, "payload" => { "image" => IMAGE_REF, "source_sha" => sha, "secrets" => secrets } }
end

market = %w[market-api-production market-webapp-production market-trading-lab market-trading-lab-okx-collector market-trading-lab-lead-watcher market-bot-production market-web-production].to_h do |name|
  lab = name.include?("trading-lab")
  [name, market_contract(name, inherited: lab || name == "market-web-production", production: lab)]
end
records = { "market-api-production" => record(11), "market-webapp-production" => record(12), "market-trading-lab" => record(13) }
options = attested.merge("extra_contracts" => market, "records" => records)
lab = plan(options.dup, "--workload", "market-trading-lab")
expect("lab inherits current core envelope", lab, ok: true, count: 0)
lab = plan(options.merge("records" => records.reject { |name, _| name == "market-trading-lab" }), "--workload", "market-trading-lab")
expect("first lab", lab, ok: true, count: 1)
abort("lab must resolve production tag") unless lab[:calls].include?("#{IMAGE}:production-#{SHA}")
abort("lab must not resolve its own envelope") if lab[:calls].include?("#{IMAGE}:production-#{SHA}.secrets")
abort("lab inherits the exact core envelope") unless lab[:deliveries].first["secrets"] == SECRETS_REF
abort("lab must verify inherited envelope") unless lab[:calls].include?("attestation verify oci://#{SECRETS_REF}")
expect("lab waits for stale core", plan(options.merge("records" => records.merge("market-api-production" => record(11, sha: "c" * 40))), "--workload", "market-trading-lab"), ok: true, count: 0)
expect("lab refuses missing envelope", plan(options.merge("records" => records.merge("market-api-production" => record(11, secrets: ""))), "--workload", "market-trading-lab"), ok: true, count: 0)
expect("bot waits for stale lab", plan(options.merge("records" => records.merge("market-trading-lab" => record(13, sha: "c" * 40))), "--workload", "market-bot-production"), ok: true, count: 0)
expect("bot waits for stale WebApp", plan(options.merge("records" => records.merge("market-webapp-production" => record(12, sha: "c" * 40))), "--workload", "market-bot-production"), ok: true, count: 0)
expect("bot waits for failed core", plan(options.merge("records" => records.merge("market-api-production" => record(11, state: "failure"))), "--workload", "market-bot-production"), ok: true, count: 0)
expect("bot after current dependencies", plan(options.dup, "--workload", "market-bot-production"), ok: true, count: 1)
expect("web waits for stale WebApp", plan(options.merge("records" => records.merge("market-webapp-production" => record(12, sha: "c" * 40))), "--workload", "market-web-production"), ok: true, count: 0)
expect("web waits for failed core", plan(options.merge("records" => records.merge("market-api-production" => record(11, state: "failure"))), "--workload", "market-web-production"), ok: true, count: 0)
web = plan(options.dup, "--workload", "market-web-production")
expect("web after current dependencies", web, ok: true, count: 1)
abort("web inherits the exact core envelope") unless web[:deliveries].first["secrets"] == SECRETS_REF
expect("collector waits for current lab", plan(options.merge("records" => records.reject { |name, _| name == "market-trading-lab" }), "--workload", "market-trading-lab-okx-collector"), ok: true, count: 0)
expect("collector after current lab", plan(options.dup, "--workload", "market-trading-lab-okx-collector"), ok: true, count: 1)
expect("watcher waits for current lab", plan(options.merge("records" => records.reject { |name, _| name == "market-trading-lab" }), "--workload", "market-trading-lab-lead-watcher"), ok: true, count: 0)
expect("watcher waits for stale lab", plan(options.merge("records" => records.merge("market-trading-lab" => record(13, sha: "c" * 40))), "--workload", "market-trading-lab-lead-watcher"), ok: true, count: 0)
expect("watcher after current lab", plan(options.dup, "--workload", "market-trading-lab-lead-watcher"), ok: true, count: 1)
watcher = "market-trading-lab-lead-watcher"
revision = Digest::SHA256.hexdigest(JSON.generate(YAML.safe_load(market.fetch(watcher))))
delivered_watcher = record(14)
delivered_watcher.fetch("payload")["config_revision"] = revision
with_watcher = options.merge("records" => records.merge(watcher => delivered_watcher))
expect("watcher skips unchanged config", plan(with_watcher, "--workload", watcher), ok: true, count: 0)
enabled = market.fetch(watcher).sub("  runtime:\n", "  runtime:\n    environment: [TRADING_LAB_WATCH_LEADERS=CEB867A1A00B6682]\n")
expect("watcher delivers a changed list with the same image", plan(with_watcher.merge("extra_contracts" => market.merge(watcher => enabled)), "--workload", watcher), ok: true, count: 1)
disabled = enabled.sub("=CEB867A1A00B6682", "=")
stopping = plan(with_watcher.merge("records" => { watcher => delivered_watcher }, "extra_contracts" => market.merge(watcher => disabled)), "--workload", watcher)
expect("watcher stops even when dependencies are missing", stopping, ok: true, count: 1)
stop_entry = stopping[:deliveries].fetch(0)
abort("watcher stop must not resolve an image or secrets") unless stop_entry["stop"] && !stop_entry.key?("image") && !stop_entry.key?("secrets")
stopped = record(15, sha: "", secrets: "")
stopped["payload"].merge!("image" => "", "config_revision" => stop_entry.fetch("config_revision"))
expect("watcher does not repeat a successful stop", plan(with_watcher.merge("records" => { watcher => stopped }, "extra_contracts" => market.merge(watcher => disabled)), "--workload", watcher), ok: true, count: 0)
expect("watcher resumes once the list is restored", plan(options.merge("records" => records.merge(watcher => stopped)), "--workload", watcher), ok: true, count: 1)
# Any workload orders itself by its contract alone: a new client needs only yaml.
newcomer = CONTRACT.sub("name: example-site", "name: client-ten").sub("    signerWorkflow: .github/workflows/publish.yml\n",
                                                                       "    signerWorkflow: .github/workflows/publish.yml\n    after:\n      - market-api-production\n")
with_newcomer = options.merge("extra_contracts" => market.merge("client-ten" => newcomer))
expect("a new client waits for what its contract names", plan(with_newcomer.merge("records" => records.merge("market-api-production" => record(11, state: "failure"))), "--workload", "client-ten"), ok: true, count: 0)
expect("a new client follows once that is current", plan(with_newcomer, "--workload", "client-ten"), ok: true, count: 1)
puts "Delivery planner: existing and Market dependency cases passed"
