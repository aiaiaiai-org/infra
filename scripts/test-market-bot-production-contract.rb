#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "yaml"

root = File.expand_path("..", __dir__)
load_contract = ->(path) { YAML.safe_load(File.read(File.join(root, path)), aliases: false) }
bot = load_contract.call("contracts/services/market-bot-production.yaml")
test_bot = load_contract.call("contracts/services/market-bot-test.yaml")
edge = load_contract.call("contracts/edges/aiaiaiai-dev-edge.yaml")
server = load_contract.call("contracts/servers/edge-dev-1.yaml")
caddy = File.read(File.join(root, "deploy/edge/Caddyfile"))
upstream_checks = File.read(File.join(root, "deploy/edge/check-upstreams.sh"))

abort "wrong production bot owner" unless bot.dig("metadata", "owner") == "0xda-market/telegram-bot"
spec = bot.fetch("spec")
runtime = spec.fetch("runtime")
abort "production must use its own identity and port" unless
  spec["deployment"] == "production" &&
  spec["aliases"] == ["market-bot-production"] &&
  spec["port"] == 1927 &&
  runtime["kind"] == "container"
abort "production bot not placed on edge-dev-1" unless server.dig("spec", "workloads").include?("market-bot-production")
abort "must not reuse test bot alias" if spec["aliases"] == test_bot.dig("spec", "aliases")

environment = runtime.fetch("environment")
%w[
  DEPLOY_ENV=production
  MARKET_CORE_ENV=production
  PORT=1927
  WATCH_LIST_STATE_DIR=/data/watch-lists
  REGISTER_TELEGRAM_WEBHOOK=0
  REGISTER_TELEGRAM_WEBAPP=0
  TRADING_LAB_ORIGIN=http://market-trading-lab:1927
  PRISM_HUB_BASE_URL=https://api.aiaiaiai.org/prism-hub
  NILX_IDENTITY_URL=https://nilx.one
  NILX_LINK_URL=https://nilx.one/
].each { |key| abort "missing safe production environment #{key}" unless environment.include?(key) }
abort "production watch lists require a persistent volume" unless
  runtime.fetch("volumes").include?("market-bot-production-state:/data")
abort "production credentials cannot be plain environment strings" if
  environment.any? { |line| line.start_with?("TELEGRAM_BOT_TOKEN=", "MARKET_API_TOKEN=", "PRISM_MARKET_HUB_TOKEN=") }

expected_secrets = %w[
  TELEGRAM_BOT_TOKEN=TELEGRAM_BOT_TOKEN
  TELEGRAM_WEBHOOK_SECRET=TELEGRAM_WEBHOOK_SECRET
  MARKET_API_TOKEN=MARKET_API_TOKEN
  TRADING_LAB_TOKEN=TRADING_LAB_TOKEN
  PRISM_MARKET_HUB_TOKEN=PRISM_MARKET_HUB_TOKEN
  NILX_PARTNER_TOKEN=PARTNER_LOOKUP_TOKEN
  CHANNEL_ASSERTION_SECRET=CHANNEL_ASSERTION_SECRET
]
abort "unexpected secrets mapping" unless runtime.fetch("secrets").sort == expected_secrets.sort
abort "production must supply its own bot identity, API and public URL" unless
  runtime.fetch("producerEnvironment").sort == %w[TELEGRAM_BOT_USERNAME MARKET_API_URL PUBLIC_URL].sort
abort "prod must never share dev's delivery image" if
  spec.dig("delivery", "image") == test_bot.dig("spec", "delivery", "image")
abort "production bot must use its attested delivery" unless spec.fetch("delivery") == {
  "image" => "ghcr.io/0xda-market/telegram-bot-production",
  "branch" => "master",
  "signerWorkflow" => ".github/workflows/publish-production.yml",
  "after" => %w[market-api-production market-webapp-production market-trading-lab]
}

route = edge.dig("spec", "routes").find { |entry| entry["service"] == "market-bot-production" }
abort "production edge route missing" unless
  route &&
  route["pathPrefix"] == "/bot/" &&
  route["upstream"] == "market-bot-production:1927"
abort "Caddy must use production contract port" unless
  caddy.include?("reverse_proxy market-bot-production:1927") &&
  !caddy.include?("reverse_proxy market-bot-production:10000")
abort "development Caddy route must be untouched" unless
  caddy.include?("reverse_proxy market-bot-development:10000")
abort "production upstream health check must use contract port" unless
  upstream_checks.include?("http://market-bot-production:#{spec.fetch("port")}/health") &&
  !upstream_checks.include?("http://market-bot-production:10000/health")
abort "development bot health check must stay on test port" unless
  upstream_checks.include?("http://market-bot-development:10000/health")

puts "production bot release contract verified"

identity = load_contract.call("contracts/services/nilxone-identity.yaml")
core = load_contract.call("contracts/services/market-api-production.yaml")
abort "Identity must receive the same partner read token" unless identity.dig("spec", "delivery", "envelope").include?("PARTNER_LOOKUP_TOKEN")
abort "Core must receive the same partner token" unless core.dig("spec", "runtime", "secrets").include?("ISSUER_DIRECTORY_TOKEN=PARTNER_LOOKUP_TOKEN")
abort "Core must verify the bot's signed customer" unless core.dig("spec", "runtime", "secrets").include?("CHANNEL_ASSERTION_SECRET=CHANNEL_ASSERTION_SECRET")
abort "the bot must never receive issuer debit authority" if runtime.fetch("secrets").any? { |entry| entry.include?("NILX_BROWSER_HANDOFF_TOKEN") || entry.include?("ISSUER_API_TOKEN") }
abort "development must not acquire production wallet configuration" if
  test_bot.dig("spec", "runtime", "environment").any? { |entry| entry.start_with?("NILX_IDENTITY_URL=", "NILX_LINK_URL=") }

# The pilot shares one read-only IPC mount with the production bot.
demo = load_contract.call("contracts/services/market-okx-demo.yaml")
worker = demo.fetch("spec")
run = worker.fetch("runtime")
abort "wrong demo placement" unless demo.dig("metadata", "owner") == bot.dig("metadata", "owner") &&
  worker["placement"] == spec["placement"] && server.dig("spec", "workloads").include?("market-okx-demo")
abort "unexpected demo ingress" unless worker["deployment"] == "production" &&
  worker["healthKind"] == "container" && !worker.key?("public") &&
  edge.dig("spec", "routes").none? { |r| r["service"] == "market-okx-demo" }
abort "unexpected demo publisher" unless worker["delivery"] == {
  "mode" => "manual", "image" => "ghcr.io/0xda-market/okx-demo",
  "branch" => "master", "signerWorkflow" => ".github/workflows/publish-okx-demo.yml"
}
abort "unexpected worker entrypoint" unless run["command"] == %w[python3 /app/worker.py]
abort "incorrect worker mounts" unless run["volumes"].sort == %w[
  market-okx-demo-ipc:/run/okx-demo market-okx-demo-ledger:/var/lib/okx-demo
]
abort "missing socket" unless environment.include?("OKX_DEMO_SOCKET=/run/okx-demo/worker.sock") &&
  run["environment"].include?("DEMO_SOCKET=/run/okx-demo/worker.sock") &&
  run["environment"].include?("DEMO_DIR=/var/lib/okx-demo")
abort "unexpected demo secret" unless !run.key?("secretsFrom") &&
  run["secrets"].sort == %w[CHAT KEY PASSPHRASE SECRET UID].map { |key| "DEMO_#{key}=DEMO_#{key}" }
Dir.glob(File.join(root, "contracts/services/*.yaml")).each do |path|
  next if File.basename(path) == "market-okx-demo.yaml"

  mounts = Array(YAML.safe_load(File.read(path)).dig("spec", "runtime", "volumes"))
  expected = File.basename(path) == "market-bot-production.yaml" ? ["market-okx-demo-ipc:/run/okx-demo:ro"] : []
  abort "unexpected access to demo volumes in #{path}" unless mounts.grep(/\Amarket-okx-demo-/) == expected
end

# The live worker holds real exchange keys. Only it has them and its state; the bot has its socket.
live = load_contract.call("contracts/services/market-okx-live.yaml")
worker = live.fetch("spec")
run = worker.fetch("runtime")
abort "wrong live placement" unless live.dig("metadata", "owner") == bot.dig("metadata", "owner") &&
  worker["placement"] == spec["placement"] && server.dig("spec", "workloads").include?("market-okx-live")
abort "unexpected live ingress" unless worker["deployment"] == "production" &&
  worker["healthKind"] == "container" && !worker.key?("public") && !worker.key?("jobs") && !worker.key?("diagnostics") &&
  edge.dig("spec", "routes").none? { |r| r["service"] == "market-okx-live" }
abort "real funds need a manual delivery" unless worker["delivery"] == {
  "mode" => "manual", "image" => "ghcr.io/0xda-market/okx-live",
  "branch" => "master", "signerWorkflow" => ".github/workflows/publish-okx-live.yml"
}
abort "unexpected live entrypoint" unless run["command"] == %w[python3 /app/worker.py]
abort "incorrect live mounts" unless run["volumes"].sort == %w[market-okx-live-ipc:/run/live market-okx-live-state:/state]
cap = run["environment"].filter_map { |entry| entry[/\ALIVE_CAP_USDT=(\d+)\z/, 1] }
abort "the live cap must be 1 to 100 USDT" unless cap.size == 1 && (1..100).cover?(cap.first.to_i)
abort "unexpected live secret" unless !run.key?("secretsFrom") &&
  run["secrets"].sort == %w[CHAT KEY PASSPHRASE SECRET UID].map { |key| "LIVE_#{key}=LIVE_#{key}" }
abort "the bot must not turn on real funds here" if environment.any? { |entry| entry.start_with?("OKX_LIVE_ENABLED=") }
Dir.glob(File.join(root, "contracts/services/*.yaml")).each do |path|
  next if File.basename(path) == "market-okx-live.yaml"

  other = YAML.safe_load(File.read(path)).dig("spec", "runtime") || {}
  expected = File.basename(path) == "market-bot-production.yaml" ? ["market-okx-live-ipc:/run/live:ro"] : []
  abort "unexpected access to live volumes in #{path}" unless Array(other["volumes"]).grep(/\Amarket-okx-live-/) == expected
  abort "live credentials in #{path}" if Array(other["secrets"]).grep(/LIVE_(KEY|SECRET|PASSPHRASE)/).any?
end
