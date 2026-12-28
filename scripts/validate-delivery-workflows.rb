#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# The delivery workflows only run on a schedule or by dispatch, never on a pull
# request, so CI checks their wiring here: they parse, each caller passes inputs
# its callee declares (and every required one), and secrets are inherited down
# to Deploy workload, which holds the SSH credentials.

require "yaml"

ROOT = File.expand_path("..", __dir__)

def workflow(name)
  path = File.join(ROOT, ".github", "workflows", name)
  YAML.safe_load(File.read(path), aliases: false)
rescue Psych::SyntaxError => e
  abort("#{name}: invalid YAML: #{e.message}")
end

def triggers(document)
  document[true] || document["on"]
end

def call_inputs(name)
  triggers(workflow(name)).fetch("workflow_call").fetch("inputs")
end

def check_call(caller_name, job_name, callee)
  job = workflow(caller_name).fetch("jobs").fetch(job_name)
  abort("#{caller_name}: #{job_name} must use ./.github/workflows/#{callee}") unless job["uses"] == "./.github/workflows/#{callee}"
  abort("#{caller_name}: #{job_name} must pass secrets: inherit") unless job["secrets"] == "inherit"

  declared = call_inputs(callee)
  passed = job.fetch("with").keys
  unknown = passed - declared.keys
  abort("#{caller_name}: #{job_name} passes undeclared inputs #{unknown.join(', ')}") unless unknown.empty?
  missing = declared.select { |_, spec| spec["required"] }.keys - passed
  abort("#{caller_name}: #{job_name} omits required inputs #{missing.join(', ')}") unless missing.empty?
end

reconcile = triggers(workflow("reconcile-deliveries.yml"))
abort("reconcile-deliveries.yml: must run on a schedule") unless reconcile.key?("schedule")
abort("reconcile-deliveries.yml: must allow workflow_dispatch") unless reconcile.key?("workflow_dispatch")
check_call("reconcile-deliveries.yml", "deliver", "deliver-workload.yml")
check_call("deliver-workload.yml", "deploy", "deploy-workload.yml")
deploy_with = workflow("deliver-workload.yml").dig("jobs", "deploy", "with")
abort("deliver-workload.yml: deploy must pin ref to inputs.source_sha") unless
  deploy_with["ref"].to_s.include?("inputs.source_sha")
relay = triggers(workflow("relay-diagnostics.yml"))
abort("relay-diagnostics.yml: must run on a schedule") unless relay.key?("schedule")
abort("relay-diagnostics.yml: must allow workflow_dispatch") unless relay.key?("workflow_dispatch")
check_call("relay-diagnostics.yml", "diagnose", "diagnose-workloads.yml")
# Reads and records only: no job may write contents, and the SSH step runs in the target's Environment.
diagnose = workflow("diagnose-workloads.yml")
abort("diagnose-workloads.yml: permissions must stay contents: read, deployments: write") unless
  diagnose["permissions"] == { "contents" => "read", "deployments" => "write" }
abort("diagnose-workloads.yml: collect must run in the target Environment") unless
  diagnose.dig("jobs", "collect", "environment", "name").to_s.include?("inputs.target")
jobs_relay = triggers(workflow("relay-jobs.yml"))
abort("relay-jobs.yml: must run on a schedule") unless jobs_relay.key?("schedule")
abort("relay-jobs.yml: must allow workflow_dispatch") unless jobs_relay.key?("workflow_dispatch")
check_call("relay-jobs.yml", "run", "run-job.yml")
# Records only: no job may write contents, and the SSH step runs in the target's Environment.
run_job = workflow("run-job.yml")
abort("run-job.yml: permissions must stay contents: read, deployments: write") unless
  run_job["permissions"] == { "contents" => "read", "deployments" => "write" }
abort("run-job.yml: run must run in the target Environment") unless
  run_job.dig("jobs", "run", "environment", "name").to_s.include?("inputs.target")
abort("run-job.yml: run must follow the record, so a request runs at most once") unless
  Array(run_job.dig("jobs", "run", "needs")).include?("record")
telegram = triggers(workflow("deliver-telegram-runtime-edge-dev-1.yml"))
abort("Telegram delivery must be manual only") if telegram.key?("schedule")
pair = telegram.fetch("workflow_dispatch").fetch("inputs")
%w[core_sha bot_sha].each do |name|
  abort("Telegram delivery requires reviewed #{name}") unless pair.fetch(name)["required"] == true
end
# A recovery copy is sealed to the key a reviewed contract names: a dispatch chooses only the workload.
export = workflow("export-workload-state.yml")
abort("export-workload-state.yml: must be manual and take only the workload") unless
  triggers(export).keys == ["workflow_dispatch"] && triggers(export).dig("workflow_dispatch", "inputs").keys == ["workload"]
abort("export-workload-state.yml: the recipient must come from the server contract") unless
  export.dig("jobs", "export", "env", "RECIPIENT") == "${{ needs.resolve.outputs.recipient }}" &&
  export.dig("jobs", "resolve", "outputs", "recipient") == "${{ steps.resolve.outputs.recovery_recipient }}"
puts "Delivery workflows: wiring validated"
