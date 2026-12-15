# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "yaml"

# One public host of an edge, built from the routes its edge contract declares for it.
# deploy/aiaiaiai-edge-dev-1/route-site.sh activates what this renders; nothing about a
# particular host or client lives in code.
#
# The rendered site file starts with directives the route script reads, then the Caddy block:
#
#   #@ host market.nilx.one
#   #@ upstream market-bot-production:1927 /health   (checked from inside the ingress)
#   #@ probe /bot/health                             (checked over HTTPS after activation)
#   market.nilx.one {
#       ...
#   }
module EdgeSite
  module_function

  ROOT = File.expand_path("../..", __dir__)

  def edge(name)
    path = File.join(ROOT, "contracts", "edges", "#{name}.yaml")
    abort("unknown edge #{name}") unless File.file?(path)
    YAML.safe_load(File.read(path), aliases: false)
  end

  def routes(edge_contract, host)
    abort("host must be a literal name, not #{host}") unless host.match?(/\A[a-z0-9]([a-z0-9.-]*[a-z0-9])?\z/)

    found = Array(edge_contract.dig("spec", "routes")).select { |route| route["host"] == host }
    abort("the edge declares no route for #{host}") if found.empty?
    found
  end

  # Caddy tries handles in file order, so a longer prefix goes first and the root goes last.
  def ordered(routes)
    routes.each_with_index.sort_by { |route, index| [route["pathPrefix"] == "/" ? 1 : 0, -route["pathPrefix"].length, index] }.map(&:first)
  end

  def block(edge_contract, host)
    lines = ["#{host} {", "    encode zstd gzip"]
    selected = ordered(routes(edge_contract, host))
    redirects = selected.select { |route| route["redirectBare"] }
    unless redirects.empty?
      lines << ""
      redirects.each do |route|
        bare = route["pathPrefix"].delete_suffix("/")
        lines << "    redir #{bare} #{bare}/?{query} 308"
      end
    end
    selected.each do |route|
      prefix = route["pathPrefix"]
      opening = if prefix == "/"
                  "handle {"
                elsif route["stripPrefix"]
                  "handle_path #{prefix}* {"
                else
                  "handle #{prefix}* {"
                end
      lines.push("", "    #{opening}", "        reverse_proxy #{route.fetch('upstream')}", "    }")
    end
    lines << "}"
    "#{lines.join("\n")}\n"
  end

  def site(edge_contract, host)
    selected = ordered(routes(edge_contract, host))
    directives = ["#@ host #{host}"]
    selected.each { |route| directives << "#@ upstream #{route.fetch('upstream')} #{route.fetch('health')}" }
    # A public probe must reach the route it checks: through a stripped prefix, at the root, or
    # under a kept prefix. A kept prefix whose health lies elsewhere is checked from inside only.
    selected.each do |route|
      prefix = route["pathPrefix"]
      health = route.fetch("health")
      if route["stripPrefix"] && prefix != "/"
        directives << "#@ probe #{prefix.delete_suffix('/')}#{health}"
      elsif prefix == "/" || health.start_with?(prefix)
        directives << "#@ probe #{health}"
      end
    end
    "#{directives.uniq.join("\n")}\n#{block(edge_contract, host)}"
  end
end
