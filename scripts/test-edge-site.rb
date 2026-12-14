#!/usr/bin/env ruby
# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

# The Caddy block of a host comes from its edge contract alone: a new host is a few lines of yaml.

require_relative "lib/edge_site"

def check(condition, message)
  abort("FAIL: #{message}") unless condition
end

# A tenth client, described only by its routes.
edge = {
  "spec" => {
    "routes" => [
      { "host" => "ten.example.test", "pathPrefix" => "/", "stripPrefix" => false,
        "upstream" => "ten-web:1927", "health" => "/health" },
      { "host" => "ten.example.test", "pathPrefix" => "/v1/", "stripPrefix" => false,
        "upstream" => "ten-api:1927", "health" => "/ready" },
      { "host" => "ten.example.test", "pathPrefix" => "/bot/", "stripPrefix" => true, "redirectBare" => true,
        "upstream" => "ten-bot:1927", "health" => "/health" },
      { "host" => "ten.example.test", "pathPrefix" => "/bot/admin/", "stripPrefix" => true,
        "upstream" => "ten-admin:1927", "health" => "/health" },
      { "host" => "other.example.test", "pathPrefix" => "/", "stripPrefix" => false,
        "upstream" => "other:1927", "health" => "/health" }
    ]
  }
}

block = EdgeSite.block(edge, "ten.example.test")
check(block.start_with?("ten.example.test {\n") && block.end_with?("\n}\n"), "one whole site block")
check(!block.include?("other:1927"), "only the host's own routes")
check(block.include?("    redir /bot /bot/?{query} 308\n"), "a bare prefix keeps its query")
check(block.include?("    handle_path /bot/* {\n        reverse_proxy ten-bot:1927\n    }"), "a stripped prefix is handle_path")
check(block.include?("    handle /v1/* {\n        reverse_proxy ten-api:1927\n    }"), "a kept prefix is handle")
order = ["handle_path /bot/admin/*", "handle_path /bot/*", "handle /v1/*", "handle {"].map { |marker| block.index(marker) }
check(order.none?(&:nil?) && order == order.sort, "longer prefixes first, the root last")
check(block.index("redir /bot ") < block.index("handle_path"), "redirects before any handle")

site = EdgeSite.site(edge, "ten.example.test")
directives = site.lines.take_while { |line| line.start_with?("#@ ") }.map(&:chomp)
check(directives.first == "#@ host ten.example.test", "the site names its host")
check(directives.include?("#@ upstream ten-api:1927 /ready"), "each upstream with its own health path")
check(directives.include?("#@ probe /bot/health") && directives.include?("#@ probe /bot/admin/health"),
      "a stripped prefix is probed through it")
check(directives.include?("#@ probe /health"), "the root probes its health as is")
check(!directives.include?("#@ probe /ready"), "a kept prefix whose health is outside it is not probed publicly (the root would answer)")
check(site.end_with?(block), "the block follows the directives")

%w[${NILX_WEB_DOMAIN} market.nilx.one/x].each do |bad|
  pid = fork do
    $stderr.reopen(File::NULL)
    EdgeSite.block(edge, bad)
  end
  Process.wait(pid)
  check(!$?.success?, "#{bad} is not a literal host")
end

# market.nilx.one, from the real contract: the root is the web host, Core under /api/, the bot under /bot/.
market = EdgeSite.block(EdgeSite.edge("aiaiaiai-dev-edge"), "market.nilx.one")
check(market == <<~CADDY, "market.nilx.one renders the reviewed block")
  market.nilx.one {
      encode zstd gzip

      redir /bot /bot/?{query} 308

      handle_path /bot/* {
          reverse_proxy market-bot-production:1927
      }

      handle_path /api/* {
          reverse_proxy market-api-production:1927
      }

      handle {
          reverse_proxy market-web-production:1927
      }
  }
CADDY

puts "edge sites render from their contracts"
