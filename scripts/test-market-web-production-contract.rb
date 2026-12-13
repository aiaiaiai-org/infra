#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# market.nilx.one's route split: the web host owns the site root, Core moves to
# /api/ and the bot keeps /bot/, both with their prefixes stripped. The web host
# holds no secret of its own: it takes Core's client token from Core's envelope.

require "yaml"

root = File.expand_path("..", __dir__)
load_contract = ->(relative) { YAML.safe_load(File.read(File.join(root, relative)), aliases: false) }
web = load_contract.call("contracts/services/market-web-production.yaml")
edge = load_contract.call("contracts/edges/aiaiaiai-dev-edge.yaml")
server = load_contract.call("contracts/servers/edge-dev-1.yaml")
script = File.read(File.join(root, "deploy/aiaiaiai-edge-dev-1/route-market-production.sh"), encoding: "UTF-8")

abort "unexpected owner" unless web.dig("metadata", "owner") == "0xda-market/web"
spec = web.fetch("spec")
runtime = spec.fetch("runtime")
abort "must be a production container on the contract port" unless
  spec["deployment"] == "production" && spec["port"] == 1927 && runtime["environment"].include?("PORT=1927")
abort "must reach Core inside the network" unless runtime["environment"].include?("MARKET_API_URL=http://market-api-production:1927")
abort "must know its public address" unless runtime["environment"].include?("PUBLIC_URL=https://market.nilx.one")
abort "the web host takes only Core's client token, from Core's envelope" unless
  runtime["secretsFrom"] == "market-api-production" && runtime["secrets"] == ["MARKET_API_TOKEN=PUBLIC_API_TOKEN"]
abort "no secret may also be a plain variable" if runtime["environment"].any? { |entry| entry.start_with?("MARKET_API_TOKEN=") }
abort "production web must use attested automatic delivery" unless spec["delivery"] == {
  "image" => "ghcr.io/0xda-market/web", "branch" => "main", "signerWorkflow" => ".github/workflows/ci.yml"
}
abort "must be placed on edge-dev-1" unless server.dig("spec", "workloads").include?("market-web-production")

routes = edge.dig("spec", "routes").select { |route| route["host"] == "market.nilx.one" }
by_prefix = routes.to_h { |route| [route["pathPrefix"], route] }
abort "market.nilx.one must have exactly /, /api/ and /bot/" unless by_prefix.keys.sort == %w[/ /api/ /bot/]
{
  "/" => ["market-web-production:1927", false],
  "/api/" => ["market-api-production:1927", true],
  "/bot/" => ["market-bot-production:1927", true]
}.each do |prefix, (upstream, strip)|
  route = by_prefix.fetch(prefix)
  abort "#{prefix} must go to #{upstream}" unless route["upstream"] == upstream
  abort "#{prefix} stripPrefix must be #{strip}" unless route["stripPrefix"] == strip
end

block = script[/cat >"\$work_dir\/market" <<'CADDY'\n(.*?)\nCADDY/m, 1] || abort("route script has no Market block")
previous = script[/cat >"\$work_dir\/previous" <<'CADDY'\n(.*?)\nCADDY/m, 1] || abort("route script has no previous block")
expect = lambda do |text, fragment, message|
  abort message unless text.include?(fragment)
end
expect.call(block, "handle_path /bot/* {\n        reverse_proxy market-bot-production:1927", "bot must keep /bot/")
expect.call(block, "handle_path /api/* {\n        reverse_proxy market-api-production:1927", "Core must be under /api/")
expect.call(block, "handle {\n        reverse_proxy market-web-production:1927", "the root must be the web host")
expect.call(block, "redir /bot /bot/?{query} 308", "a bare /bot?provider=... must reach the bot with its query")
abort "/bot must redirect before the root handles it" unless block.index("redir /bot ") < block.index("handle {")
abort "the bot and Core prefixes must come before the root" unless
  block.index("handle_path /bot/*") < block.index("handle {") && block.index("handle_path /api/*") < block.index("handle {")
abort "activation may replace only the earlier reviewed block" unless
  previous.include?("handle {\n        reverse_proxy market-api-production:1927") && !previous.include?("market-web-production")
%w[/health /api/health /bot/health].each do |path|
  abort "activation must probe #{path}" unless script.include?(%(probe "$domain" #{path}))
end
abort "validation must check the web upstream" unless
  script.include?("for upstream in market-bot-production market-api-production market-web-production; do")

puts "production web host and market.nilx.one route split verified"
