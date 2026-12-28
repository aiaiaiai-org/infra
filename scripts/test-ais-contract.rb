#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# The aiaiaiai Identity Service runs on edge-dev-1 (owner, 2026-12-25). A second identity store or
# an unattended delivery would lock people out, so its contract stays manual, keeps its secrets on
# the host beside one volume, and owns the whole issuer host its consumers name.

require "yaml"
require_relative "lib/edge_site"

ROOT = File.expand_path("..", __dir__)

def yaml(path)
  YAML.safe_load(File.read(File.join(ROOT, path), encoding: "UTF-8"), aliases: false)
end

HOST = "auth.aiaiaiai.org"
spec = yaml("contracts/services/4x-ais.yaml").fetch("spec")
abort("AIS must be delivered only by an explicit dispatch") unless spec.dig("delivery", "mode") == "manual"
abort("AIS must keep its secrets on the host") unless spec.dig("runtime", "prepareEnvSecrets") == true
abort("AIS secrets must not come from an envelope or an Environment") if spec.dig("runtime", "secrets") || spec.dig("delivery", "envelope")
abort("AIS must have exactly its data volume") unless spec.dig("runtime", "volumes") == ["4x-ais-data:/data"]

placed = Dir.glob(File.join(ROOT, "contracts/servers/*.yaml")).select do |path|
  Array(YAML.safe_load(File.read(path), aliases: false).dig("spec", "workloads")).include?("4x-ais")
end
abort("AIS must be placed on edge-dev-1 only") unless placed.map { |path| File.basename(path) } == ["edge-dev-1.yaml"]

routes = EdgeSite.routes(EdgeSite.edge("aiaiaiai-dev-edge"), HOST)
abort("the issuer host must go to AIS whole") unless
  routes.length == 1 && routes[0].values_at("pathPrefix", "stripPrefix", "upstream") == ["/", false, "4x-ais:1927"]

environment = Array(yaml("contracts/services/nilxone-identity.yaml").dig("spec", "runtime", "environment"))
abort("nilxone-identity lost its AIS issuer") unless environment.include?("AIAIAIAI_SIGN_IN_ISSUER=https://#{HOST}")
abort("the Telegram runtime no longer reads the AIS issuer") unless
  File.read(File.join(ROOT, "deploy/telegram-runtime/activate.sh"), encoding: "UTF-8").include?("https://#{HOST}")

puts "AIS contract: manual on edge-dev-1, secrets on the host, issuer host routed whole"
