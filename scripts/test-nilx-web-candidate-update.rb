#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "yaml"

workflow_path = File.expand_path("../.github/workflows/update-nilx-web-candidate.yml", __dir__)
workflow = File.read(workflow_path, encoding: "UTF-8")
flow = YAML.load_file(workflow_path)
script = File.read(File.expand_path("../deploy/nilx-web-candidate/update.sh", __dir__), encoding: "UTF-8")

def require_contract(value, message)
  abort message unless value
end

require_contract(workflow.match?(/^on:\n  workflow_dispatch:/), "must be manual-only")
require_contract(workflow.include?("github.ref == 'refs/heads/master'"), "must require master")
require_contract(flow.dig("jobs", "update", "environment", "name") == "edge-dev-1", "must use the edge-dev-1 Environment")
require_contract(workflow.include?("StrictHostKeyChecking=yes") && workflow.include?("vars.SSH_HOST_ED25519_PUBKEY"), "SSH host key must be pinned")
require_contract(workflow.include?('test "$SSH_HOST" = 158.220.74.54'), "must pin the VPS")
require_contract(workflow.include?('test "$CONFIRMATION" = ACTIVATE'), "activation confirmation required")
require_contract(workflow.include?('test "$CONFIRMATION" = ROLLBACK'), "rollback confirmation required")
require_contract(workflow.include?("gh attestation verify") && workflow.include?("--source-digest") &&
  workflow.include?("--deny-self-hosted-runners"), "image provenance must be verified")
require_contract(workflow.include?("group: nilx-public-ingress-edge-dev-1"), "must share the ingress concurrency group")
require_contract(!workflow.include?("INFRA_DEPLOY_TOKEN") && !workflow.include?("repository_dispatch"), "no PATs or cross-repo dispatch")
require_contract(workflow.include?("bash deploy/nilx-public-edge/public-smoke.sh"), "public smoke must run")
require_contract(workflow.include?("update.sh' rollback"), "a failed public smoke must roll back")

require_contract(script.include?('^ghcr\.io/nilx-one/web@sha256:[0-9a-f]{64}$'), "image must be a pinned nilx-one/web digest")
require_contract(script.include?("trap restore ERR"), "activation must restore the previous candidate on failure")
require_contract(script.include?("nilxone-web-candidate-previous"), "the previous candidate must be kept")
require_contract(script.include?("refusing") || script.include?("exists from an earlier update"), "must not overwrite a kept previous candidate")
require_contract(!script.match?(/\s(?:-p|--publish|--publish-all)(?:\s|=)/), "a candidate may not publish ports")
require_contract(!script.include?("docker volume rm") && !script.include?("docker network create"), "never remove volumes or create networks")
require_contract(!script.include?("nilx-public-edge-managed") && !script.include?("Caddyfile"), "must not touch the ingress")
require_contract(script.include?("/api/v1/auth/aiaiaiai/config"), "must prove the identity route through the new image")

puts "Web candidate update is manual, attested, proven aside, reversible"
