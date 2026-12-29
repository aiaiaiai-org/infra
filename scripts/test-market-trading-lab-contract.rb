#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "base64"
require "json"
require "open3"
require "tempfile"
require "yaml"
require_relative "lib/live_copy"

ROOT = File.expand_path("..", __dir__)
load_contract = ->(path) { YAML.safe_load_file(File.join(ROOT, path), aliases: false) }
service = load_contract.call("contracts/services/market-trading-lab.yaml")
server = load_contract.call("contracts/servers/edge-dev-1.yaml")
edge = load_contract.call("contracts/edges/aiaiaiai-dev-edge.yaml")
spec = service.fetch("spec")
runtime = spec.fetch("runtime")

abort "Trading Lab must belong to new owner" unless service.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid internal service settings" unless
  spec["deployment"] == "production" &&
  spec["network"] == "nilx-candidate" &&
  spec["aliases"] == ["market-trading-lab"] &&
  spec["port"] == 1927 &&
  spec["health"] == "/health" &&
  runtime["kind"] == "container"

production_delivery = { "image" => "ghcr.io/0xda-market/trading-lab", "branch" => "master", "signerWorkflow" => ".github/workflows/deploy-production.yml", "tagPrefix" => "production-" }
abort "invalid production Trading Lab delivery" unless spec["delivery"] == production_delivery
abort "Trading Lab must not declare a public origin" if spec.key?("public")
abort "unexpected Trading Lab environment" unless runtime.fetch("environment") == ["PORT=1927"]
abort "Trading Lab may only read the BTC paper capture's volume" unless runtime["volumes"] == ["market-trading-lab-quant:/var/lib/quant:ro"]
abort "Trading Lab must take its secrets from Core's envelope" unless runtime["secretsFrom"] == "market-api-production"
abort "unexpected Trading Lab secret allowlist" unless
  runtime.fetch("secrets") == ["TRADING_LAB_SERVICE_TOKEN=TRADING_LAB_SERVICE_TOKEN", "TRADING_LAB_DATABASE_URL=MARKET_DATABASE_URL"]
abort "missing edge placement" unless server.dig("spec", "workloads").include?("market-trading-lab")
abort "Trading Lab must not have a public route" if edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab" }

# Production resolves directly on the active server.
stdout, stderr, status = Open3.capture3({ "GITHUB_OUTPUT" => nil }, "ruby", File.join(ROOT, "scripts/resolve-workload-target.rb"), "market-trading-lab")
abort stderr unless status.success?
%w[target=edge-dev-1 network=nilx-candidate alias=market-trading-lab port=1927 health=/health].each do |line|
  abort "invalid resolution: #{line}" unless stdout.lines.map(&:strip).include?(line)
end

# Core's production envelope, as Core's publish job seals it.
CORE_ENVELOPE = <<~ENV
  MARKET_DATABASE_URL=postgres://market:x@market-postgres-production:1927/market
  MARKET_POSTGRES_PASSWORD=x
  PUBLIC_API_TOKEN=ci-public
  MANUAL_PROVIDER_TOKEN=ci-manual
  NILX_BROWSER_HANDOFF_TOKEN=ci-handoff-ci-handoff-ci-handoff-ci
  TRADING_LAB_SERVICE_TOKEN=ci-not-real
ENV

# Runs the deploy-time secret filter as Deploy workload does for a secretsFrom contract.
take_from_core = lambda do |secrets, envelope|
  Tempfile.create("core-envelope") do |file|
    file.write(envelope)
    file.flush
    env = { "WORKLOAD_SECRETS" => Base64.strict_encode64(secrets.join("\n") + "\n"), "WORKLOAD_SECRET_SOURCE_FILE" => file.path,
            "WORKLOAD_SECRETS_FROM" => "market-api-production" }
    out, error, code = Open3.capture3(env, "ruby", File.join(ROOT, "scripts/workload-secret-env.rb"))
    [code.success? ? Base64.strict_decode64(out).lines.sort : nil, error]
  end
end

service_env, error = take_from_core.call(runtime.fetch("secrets"), CORE_ENVELOPE)
abort error unless service_env
abort "service must receive exactly its token and Market's database URL" unless service_env ==
  ["TRADING_LAB_DATABASE_URL=postgres://market:x@market-postgres-production:1927/market\n", "TRADING_LAB_SERVICE_TOKEN=ci-not-real\n"]
abort "a Core envelope without the service token was accepted" if
  take_from_core.call(runtime.fetch("secrets"), CORE_ENVELOPE.sub(/^TRADING_LAB_SERVICE_TOKEN=.*\n/, "")).first

retired_server = load_contract.call("contracts/servers/edge-prod-1.yaml")
retired_edge = load_contract.call("contracts/edges/nilx-edge.yaml")
development = load_contract.call("contracts/services/market-trading-lab-development.yaml")
dev = development.fetch("spec")
abort "development Trading Lab owner" unless development.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid development Trading Lab settings" unless
  dev["deployment"] == "test" && dev["network"] == "nilx-edge" && dev["aliases"] == ["market-trading-lab-development"] &&
  dev["port"] == 1703 && dev["health"] == "/health" && !dev.key?("public") &&
  dev.dig("runtime", "environment") == ["PORT=1703"] &&
  dev.dig("runtime", "secrets") == ["TRADING_LAB_SERVICE_TOKEN=TRADING_LAB_SERVICE_TOKEN"]
abort "development Trading Lab delivery" unless dev["delivery"] ==
  { "image" => "ghcr.io/0xda-market/trading-lab", "branch" => "master", "signerWorkflow" => ".github/workflows/ci.yml", "mode" => "manual" }
abort "missing development placement" unless retired_server.dig("spec", "workloads").include?("market-trading-lab-development")
abort "edge-prod-1 needs an encryption recipient" unless retired_server.dig("spec", "encryptionRecipient").to_s.start_with?("ssh-ed25519 ")
abort "development Trading Lab must not have a public route" if retired_edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab-development" }
dev_out, dev_err, dev_status = LiveCopy.resolve(ROOT, "market-trading-lab-development")
abort dev_err unless dev_status.success?
%w[target=edge-prod-1 alias=market-trading-lab-development port=1703].each do |line|
  abort "invalid development resolution: #{line}" unless dev_out.lines.map(&:strip).include?(line)
end

# The OKX collector: production only, no listener, and nothing but the research database.
collector = load_contract.call("contracts/services/market-trading-lab-okx-collector.yaml")
col = collector.fetch("spec")
abort "collector owner" unless collector.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid collector settings" unless
  col["deployment"] == "production" && col["network"] == "nilx-candidate" && col["aliases"] == ["market-trading-lab-okx-collector"] &&
  col["healthKind"] == "process" && !col.key?("public") && col["delivery"] == production_delivery.merge("after" => ["market-trading-lab"]) &&
  col.dig("runtime", "command") == %w[bundle exec ruby bin/trading-lab collect-okx]
abort "collector must take its secrets from Core's envelope" unless col.dig("runtime", "secretsFrom") == "market-api-production"
abort "collector must hold only the database URL" unless col.dig("runtime", "secrets") == ["TRADING_LAB_DATABASE_URL=MARKET_DATABASE_URL"]
abort "missing collector placement" unless server.dig("spec", "workloads").include?("market-trading-lab-okx-collector")
abort "collector must not have a public route" if edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab-okx-collector" }
collector_env, error = take_from_core.call(col.dig("runtime", "secrets"), CORE_ENVELOPE)
abort error unless collector_env
# Only the mapped name reaches the collector: never the service token or Core's credentials.
abort "collector received more than the database URL" unless
  collector_env == ["TRADING_LAB_DATABASE_URL=postgres://market:x@market-postgres-production:1927/market\n"]

# The lead screener: the collector's contract with its own command, and no other setting.
screener = load_contract.call("contracts/services/market-trading-lab-lead-screener.yaml")
scr = screener.fetch("spec")
abort "screener owner" unless screener.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid screener settings" unless
  scr["deployment"] == "production" && scr["network"] == "nilx-candidate" && scr["aliases"] == ["market-trading-lab-lead-screener"] &&
  scr["healthKind"] == "process" && !scr.key?("public") && scr["delivery"] == production_delivery.merge("after" => ["market-trading-lab"]) &&
  scr.dig("runtime", "command") == %w[bundle exec ruby bin/trading-lab screen-leaders] && !scr.dig("runtime").key?("environment")
abort "screener must take its secrets from Core's envelope" unless scr.dig("runtime", "secretsFrom") == "market-api-production"
abort "screener must hold only the database URL" unless scr.dig("runtime", "secrets") == ["TRADING_LAB_DATABASE_URL=MARKET_DATABASE_URL"]
abort "missing screener placement" unless server.dig("spec", "workloads").include?("market-trading-lab-lead-screener")
abort "screener must not have a public route" if edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab-lead-screener" }
screener_env, error = take_from_core.call(scr.dig("runtime", "secrets"), CORE_ENVELOPE)
abort error unless screener_env
abort "screener received more than the database URL" unless
  screener_env == ["TRADING_LAB_DATABASE_URL=postgres://market:x@market-postgres-production:1927/market\n"]

# The lead position watcher: the collector's contract with its own command and one non-secret list.
watcher = load_contract.call("contracts/services/market-trading-lab-lead-watcher.yaml")
wat = watcher.fetch("spec")
abort "watcher owner" unless watcher.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid watcher settings" unless
  wat["deployment"] == "production" && wat["network"] == "nilx-candidate" && wat["aliases"] == ["market-trading-lab-lead-watcher"] &&
  wat["healthKind"] == "process" && !wat.key?("public") && wat["delivery"] == production_delivery.merge("after" => ["market-trading-lab"]) &&
  wat.dig("runtime", "command") == %w[bundle exec ruby bin/trading-lab watch-leaders]
abort "watcher must take its secrets from Core's envelope" unless wat.dig("runtime", "secretsFrom") == "market-api-production"
abort "watcher must hold only the database URL" unless wat.dig("runtime", "secrets") == ["TRADING_LAB_DATABASE_URL=MARKET_DATABASE_URL"]
watch_list = wat.dig("runtime", "environment").to_a.grep(/\ATRADING_LAB_WATCH_LEADERS=/)
abort "watcher needs exactly one list of watched traders" unless watch_list.size == 1
codes = watch_list.first.delete_prefix("TRADING_LAB_WATCH_LEADERS=").split(",", -1)
abort "watcher list must be empty or contain 1 to 50 distinct OKX unique codes" unless
  (0..50).cover?(codes.size) && codes.uniq.size == codes.size && codes.all? { |code| code.match?(/\A(?:[0-9A-Za-z]{16}|[0-9]{18})\z/) }
# The only other variable the watcher may carry is Hub's private feed, at one exact address, and only
# while Hub is configured to serve it and to poll the traders Market names.
feed_url = "TRADING_LAB_PRISM_POSITION_FEED_URL=http://prism-hub:1928/api/v1/position-events"
watcher_env_entries = wat.dig("runtime", "environment")
abort "watcher environment may hold only the trader list and the exact Hub feed address" unless
  [watch_list, watch_list + [feed_url]].include?(watcher_env_entries)
hub = load_contract.call("contracts/services/prism-hub.yaml").fetch("spec")
hub_env = hub.dig("runtime", "environment")
paired_hub = hub["network"] == wat["network"] && hub["aliases"].include?("prism-hub") && hub["port"] != 1928 &&
  hub_env.grep(/\APRISM_INTERNAL_FEED_PORT=/) == ["PRISM_INTERNAL_FEED_PORT=1928"] &&
  hub_env.grep(/\APRISM_TARGETS_URL=/) == ["PRISM_TARGETS_URL=http://market-trading-lab:1927/v1/watch/prism-targets"]
abort "Hub must serve the private feed on 1928 and poll Market's targets before the watcher reads it" if
  watcher_env_entries.include?(feed_url) && !paired_hub
abort "missing watcher placement" unless server.dig("spec", "workloads").include?("market-trading-lab-lead-watcher")
abort "watcher must not have a public route" if edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab-lead-watcher" }
watcher_env, error = take_from_core.call(wat.dig("runtime", "secrets"), CORE_ENVELOPE)
abort error unless watcher_env
abort "watcher received more than the database URL" unless
  watcher_env == ["TRADING_LAB_DATABASE_URL=postgres://market:x@market-postgres-production:1927/market\n"]

# The BTC paper capture: public data and its own volume, never a secret or the database.
capture = load_contract.call("contracts/services/market-trading-lab-quant.yaml")
cap = capture.fetch("spec")
abort "capture owner" unless capture.dig("metadata", "owner") == "0xda-market/trading-lab"
abort "invalid capture settings" unless
  cap["deployment"] == "production" && cap["network"] == "nilx-candidate" && cap["aliases"] == ["market-trading-lab-quant"] &&
  cap["healthKind"] == "process" && !cap.key?("public") && cap["delivery"] == production_delivery.merge("mode" => "manual", "after" => ["market-trading-lab"]) &&
  cap.dig("runtime", "command") == %w[bundle exec ruby bin/trading-lab capture-quant /var/lib/quant 2016] &&
  cap.dig("runtime", "volumes") == ["market-trading-lab-quant:/var/lib/quant"]
abort "capture must hold no secret and no setting" if %w[secrets secretsFrom environment].any? { |key| cap.fetch("runtime").key?(key) }
abort "capture may run only its report" unless cap["jobs"] ==
  { "quant-report" => { "command" => %w[bundle exec ruby bin/trading-lab quant-report /var/lib/quant], "requesters" => ["0xda-market/trading-lab"] } }
abort "missing capture placement" unless server.dig("spec", "workloads").include?("market-trading-lab-quant")
abort "capture must not have a public route" if edge.dig("spec", "routes").any? { |route| route["service"] == "market-trading-lab-quant" }

# Development deliberately has no research database (docs/market-trading-lab.md).
abort "development Trading Lab must not get a database" if dev.dig("runtime", "secrets").any? { |entry| entry.include?("DATABASE") }

puts "private Trading Lab workload placement and secret contract verified"
