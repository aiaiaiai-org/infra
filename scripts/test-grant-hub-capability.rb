#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Pins what the capability workflow may and may not do, since it changes rights in the production hub.

require "yaml"

ROOT = File.expand_path("..", __dir__)

def check(condition, message)
  abort(message) unless condition
end

workflow_path = File.join(ROOT, ".github", "workflows", "grant-hub-capability-edge-dev-1.yml")
text = File.read(workflow_path)
workflow = YAML.safe_load(text, aliases: false)
# YAML reads the key `on` as true.
triggers = workflow.fetch("on", workflow[true])
check(triggers.keys == ["workflow_dispatch"], "the capability workflow runs only on dispatch")

inputs = triggers.dig("workflow_dispatch", "inputs")
check(inputs.keys.sort == %w[capability confirmation operation product], "the inputs are operation, product, capability and confirmation")
check(inputs.dig("operation", "options") == %w[show grant revoke], "the steps are show, grant and revoke")
check(inputs.dig("capability", "options") == ["records:write"], "only the listed capabilities can be changed, and the list is records:write")
check(inputs.dig("capability", "type") == "choice", "the capability is chosen, never typed")

job = workflow.dig("jobs", "capability")
check(job.fetch("if") == "github.ref == 'refs/heads/master'", "it runs only from master")
check(job.dig("environment", "name") == "edge-dev-1", "it uses the edge-dev-1 environment, which holds the SSH identity")
check(workflow.dig("permissions") == { "contents" => "read" }, "the workflow can only read the repository")
check(!text.match?(/packages:\s*write|id-token|deployments:\s*write/), "it publishes and deploys nothing")
check(text.include?(%q(test "$CONFIRMATION" = GRANT)) && text.include?('!= show'), "changing a capability needs the confirmation GRANT; show does not")
check(text.scan(/secrets\.([A-Z_]+)/).flatten.uniq.sort == %w[SSH_HOST SSH_PRIVATE_KEY SSH_USER], "its only secrets are the SSH identity")

script = File.read(File.join(ROOT, "deploy", "aiaiaiai-edge-dev-1", "hub-capability.sh"))
check(script.include?("docker exec -i") && script.include?("prism-hub bin/rails runner"), "the step runs inside the running hub")
check(!script.match?(/docker (run|rm|restart|stop)|deploy\.sh|docker login/), "it deploys, restarts and logs in to nothing")
check(script.include?('test "$(hostname)" = edge-dev-1'), "it checks that it is on edge-dev-1")

ruby_step = File.read(File.join(ROOT, "deploy", "aiaiaiai-edge-dev-1", "hub-capability.rb"))
check(ruby_step.include?("Capabilities::ALL.include?(capability)"), "the hub accepts only a capability it knows")
check(ruby_step.include?('principal.status == "active"') && ruby_step.include?("find_by(ais_client_id: product)"), "it acts only on the active principal bound to the product")
check(!ruby_step.match?(/create!\(identifier|ServicePrincipal\.create|\.destroy\b(?!_all)|client_credential/i), "it creates no principal and touches no credential")
check(ruby_step.scan(/^puts /).size == 3 && ruby_step.scan(/^puts "(PRINCIPAL|CAPABILITIES|HAS_)/).size == 3, "it prints only the principal, its capabilities and whether it has this one")

puts "hub capability workflow boundaries are valid"
