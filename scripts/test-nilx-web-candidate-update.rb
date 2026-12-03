#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "open3"
require "yaml"

workflow_path = File.expand_path("../.github/workflows/update-nilx-web-candidate.yml", __dir__)
workflow = File.read(workflow_path, encoding: "UTF-8")
flow = YAML.load_file(workflow_path)
script_path = File.expand_path("../deploy/nilx-web-candidate/update.sh", __dir__)
script = File.read(script_path, encoding: "UTF-8")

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
pull_step = flow.dig("jobs", "update", "steps").find { |step| step["name"] == "Pull verified image with ephemeral registry login" }
require_contract(pull_step && pull_step["if"] == "inputs.operation != 'rollback'", "only validate and activate pull an image")
require_contract(pull_step["run"].include?("docker login ghcr.io") && pull_step["run"].include?("--password-stdin") &&
  pull_step["run"].include?("DOCKER_CONFIG") && pull_step["run"].include?("docker pull"), "use an ephemeral registry login for the pull")
require_contract(!script.include?("docker pull"), "the host script must use the pre-pulled digest")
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

mock_host = <<~'BASH'
  hostname() { echo edge-dev-1; }
  id() { echo deploy; }
  curl() { return 0; }
  docker() {
    printf 'docker %s\n' "$*" >&3
    case "$*" in
      *'{{.Name}}'*) return 1 ;;
      *'{{.State.Running}}'*) echo true ;;
      *'{{.Config.Image}}'*) echo old-image ;;
      *'.NetworkSettings.Networks'*) echo nilx-candidate ;;
      *'{{.State.Health.Status}}'*) echo healthy ;;
      *'/aiaiaiai/config') echo '{"enabled":true}' ;;
      *'/map/0.1.0/basemap.pmtiles')
        case "$FAIL_STEP" in
          map-missing) echo '  HTTP/1.1 404 Not Found' >&2; return 1 ;;
          map-no-range) echo '  HTTP/1.1 200 OK' >&2 ;;
          *) echo '  HTTP/1.1 206 Partial Content' >&2; return 1 ;;
        esac
        ;;
      'rename nilxone-web-candidate nilxone-web-candidate-previous')
        [[ "$FAIL_STEP" != rename ]]
        ;;
      'start nilxone-web-candidate')
        live_starts=$(( ${live_starts:-0} + 1 ))
        [[ "$FAIL_STEP" != start || "$live_starts" -gt 1 ]]
        ;;
    esac
  }
  export -f hostname id curl docker
  exec 3>&2
  exec bash "$@"
BASH

image = "ghcr.io/nilx-one/web@sha256:#{'a' * 64}"
live = "nilxone-web-candidate"
previous = "#{live}-previous"
cleanup = "docker rm --force #{live}-next"
recovery = ["docker rm --force #{live}", "docker rename #{previous} #{live}", "docker start #{live}", cleanup]
%w[map-missing map-no-range].each do |step|
  output, status = Open3.capture2e({"FAIL_STEP" => step}, "bash", "-c", mock_host, "mock-host", script_path, "activate", image)
  require_contract(status.exitstatus == 1 && output.include?("expected HTTP 206"), "expected basemap probe to fail at #{step}:\n#{output}")
  require_contract(!output.include?("docker rename #{live} #{previous}"), "must leave the live container in place at #{step}:\n#{output}")
end

%w[rename start].each do |step|
  output, status = Open3.capture2e({"FAIL_STEP" => step}, "bash", "-c", mock_host, "mock-host", script_path, "activate", image)
  commands = output.lines.map(&:chomp)
  swap = commands.index("docker rename #{live} #{previous}")
  require_contract(status.exitstatus == 1 && swap, "expected activation to fail at #{step}:\n#{output}")
  remaining = commands.drop(swap + 1)
  if step == "rename"
    require_contract(remaining == [cleanup], "failed rename may only clean up the probe:\n#{output}")
  else
    require_contract(remaining.last(recovery.length) == recovery, "failed start must restore the previous candidate:\n#{output}")
  end
end

puts "Web candidate update is manual, attested, proven aside, reversible"
