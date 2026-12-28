#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)

def reject_cross_edge_placement(workload, source, destination, expected_target)
  Dir.mktmpdir("infra-placement-") do |root|
    FileUtils.cp_r(File.join(ROOT, "contracts"), root)
    FileUtils.mkdir_p(File.join(root, "scripts"))
    FileUtils.cp(File.join(ROOT, "scripts", "validate-contracts.rb"), File.join(root, "scripts"))
    # The validator loads scripts/lib/producer_jobs.rb.
    FileUtils.cp_r(File.join(ROOT, "scripts", "lib"), File.join(root, "scripts", "lib"))

    source_path = File.join(root, "contracts", "servers", "#{source}.yaml")
    destination_path = File.join(root, "contracts", "servers", "#{destination}.yaml")
    original = YAML.safe_load(File.read(source_path))
    misplaced = YAML.safe_load(File.read(destination_path))

    abort("missing test workload #{workload} on #{source}") unless original.dig("spec", "workloads").delete(workload)
    misplaced.fetch("spec").fetch("workloads") << workload
    File.write(source_path, YAML.dump(original))
    File.write(destination_path, YAML.dump(misplaced))

    _output, errors, status = Open3.capture3("ruby", File.join(root, "scripts", "validate-contracts.rb"))
    if status.success? || !errors.include?("workload #{workload}") || !errors.include?("belongs on #{expected_target}")
      abort("cross-edge placement of #{workload} was not rejected as expected: #{errors}")
    end
  end
end

reject_cross_edge_placement("prism-hubot", "edge-dev-1", "edge-prod-1", "edge-dev-1")
reject_cross_edge_placement("prism-hub", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("prism-ai-tts", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("prism-postgres", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("prism-state-postgres", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("prism-state", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("h-ua-bot", "edge-dev-1", "edge-prod-1", "edge-dev-1")
reject_cross_edge_placement("4x-errors", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("nilxone-web", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-api-production", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-trading-lab", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-trading-lab-lead-watcher", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-trading-lab-lead-screener", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-trading-lab-okx-collector", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-trading-lab-quant", "edge-dev-1", "edge-prod-2", "edge-dev-1")
reject_cross_edge_placement("market-postgres-production", "edge-dev-1", "edge-prod-2", "edge-dev-1")

# A new client on edge-dev-1 is yaml only: its contract names the server and the server lists it.
def validate_with(changes)
  Dir.mktmpdir("infra-placement-") do |root|
    FileUtils.cp_r(File.join(ROOT, "contracts"), root)
    FileUtils.mkdir_p(File.join(root, "scripts"))
    FileUtils.cp(File.join(ROOT, "scripts", "validate-contracts.rb"), File.join(root, "scripts"))
    FileUtils.cp_r(File.join(ROOT, "scripts", "lib"), File.join(root, "scripts", "lib"))
    changes.call(root)
    Open3.capture3("ruby", File.join(root, "scripts", "validate-contracts.rb"))
  end
end

def add_client(root, declare:)
  web = File.read(File.join(root, "contracts", "services", "market-web-production.yaml"))
  client = web.gsub("market-web-production", "client-ten").sub("owner: 0xda-market/web", "owner: 0xda-market/client-ten")
               .sub("image: ghcr.io/0xda-market/web", "image: ghcr.io/0xda-market/client-ten")
               .sub(/^    secretsFrom:.*\n/, "").sub(/^    secrets:\n(      - .*\n)+/, "")
  client = client.sub(/^  # The server this workload.*\n  placement:\n    target: edge-dev-1\n/, "") unless declare
  File.write(File.join(root, "contracts", "services", "client-ten.yaml"), client)
  server_path = File.join(root, "contracts", "servers", "edge-dev-1.yaml")
  server = YAML.safe_load(File.read(server_path))
  server.fetch("spec").fetch("workloads") << "client-ten"
  File.write(server_path, YAML.dump(server))
end

_output, errors, status = validate_with(->(root) { add_client(root, declare: true) })
abort("a declared new client on edge-dev-1 was refused: #{errors}") unless status.success?
_output, errors, status = validate_with(->(root) { add_client(root, declare: false) })
abort("an undeclared 0xda-market client on edge-dev-1 was accepted") if status.success?
abort("unexpected refusal: #{errors}") unless errors.include?("workload client-ten") && errors.include?("belongs on edge-prod-1")

puts("cross-edge workload placement is rejected for every product contour; a declared client needs only yaml")
