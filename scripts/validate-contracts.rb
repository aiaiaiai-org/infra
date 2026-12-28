#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "yaml"
require_relative "lib/producer_jobs"

ROOT = File.expand_path("..", __dir__)
EDGE_GLOB = File.join(ROOT, "contracts", "edges", "*.yaml")
SERVER_GLOB = File.join(ROOT, "contracts", "servers", "*.yaml")
SERVICE_GLOB = File.join(ROOT, "contracts", "services", "*.yaml")
# The image references deploy/workload/deploy.sh accepts.
IMAGE_PATTERN = %r{\A[a-z0-9.-]+(/[a-z0-9._-]+)*(:[A-Za-z0-9_.-]+|@sha256:[0-9a-f]{64})\z}
SECRET_MAPPING_PATTERN = /\A([A-Z][A-Z0-9_]*)=([A-Z][A-Z0-9_]*)\z/


def load_yaml(path)
  YAML.safe_load(File.read(path), permitted_classes: [], aliases: false)
rescue Psych::SyntaxError => e
  abort("#{path}: invalid YAML: #{e.message}")
end


def fetch!(object, key, path)
  value = object[key]
  abort("#{path}: missing #{key}") if value.nil? || value == ""
  value
end


# Each edge is one public entrypoint on one server, with its own Docker network. A product's
# workloads join the network of the edge on the server they are placed on, and no other.
edges = {}
Dir.glob(EDGE_GLOB).sort.each do |path|
  edge = load_yaml(path)
  abort("#{path}: unsupported apiVersion") unless edge["apiVersion"] == "infra.nilx.one/v1"
  abort("#{path}: unsupported kind") unless edge["kind"] == "EdgeContract"
  abort("#{path}: owner must be aiaiaiai-org/infra") unless edge.dig("metadata", "owner") == "aiaiaiai-org/infra"

  name = fetch!(fetch!(edge, "metadata", path), "name", path)
  abort("#{path}: duplicate edge id #{name}") if edges.key?(name)
  spec = fetch!(edge, "spec", path)
  network = fetch!(spec, "network", path)
  fetch!(network, "name", path)
  abort("#{path}: network must be external") unless network["external"] == true
  edges[name] = { "path" => path, "spec" => spec }
end
abort("edge contracts: at least one edge is required") if edges.empty?

edge_networks = edges.values.map { |edge| edge.dig("spec", "network", "name") }
abort("edge contracts: two edges share a network") unless edge_networks.uniq.length == edge_networks.length

servers = {}
Dir.glob(SERVER_GLOB).sort.each do |path|
  contract = load_yaml(path)
  abort("#{path}: unsupported apiVersion") unless contract["apiVersion"] == "infra.nilx.one/v1"
  abort("#{path}: unsupported kind") unless contract["kind"] == "ServerContract"
  abort("#{path}: owner must be aiaiaiai-org/infra") unless contract.dig("metadata", "owner") == "aiaiaiai-org/infra"

  name = fetch!(fetch!(contract, "metadata", path), "name", path)
  spec = fetch!(contract, "spec", path)
  abort("#{path}: duplicate server id #{name}") if servers.key?(name)
  fetch!(spec, "role", path)
  state = spec.fetch("state", "active")
  # retired: the host is gone. Its contract keeps what was placed there until each
  # workload moves; nothing is planned or deployed to it (plan-deliveries.rb,
  # resolve-workload-target.rb).
  abort("#{path}: state must be active, provisioning or retired") unless %w[active provisioning retired].include?(state)

  runtime_root = fetch!(spec, "runtimeRoot", path)
  abort("#{path}: runtimeRoot must be absolute") unless runtime_root.is_a?(String) && runtime_root.start_with?("/")

  if state == "provisioning"
    # An enrolled host is not a deployment target until its edge and workload
    # contracts are reviewed. No implicit network or public exposure is allowed.
    abort("#{path}: provisioning server must not declare an edge network") unless spec["edgeNetwork"].nil?
    abort("#{path}: provisioning server must not expose public ports") unless spec["publicPorts"].nil?
    abort("#{path}: provisioning server must declare empty workloads") unless spec["workloads"] == []
  else
    abort("#{path}: edgeNetwork must be the network of an edge") unless edge_networks.include?(spec["edgeNetwork"])

    ports = Array(fetch!(spec, "publicPorts", path))
    abort("#{path}: publicPorts must be non-empty strings") unless ports.any? && ports.all? { |value| value.is_a?(String) && !value.empty? }

    workloads = Array(fetch!(spec, "workloads", path))
    abort("#{path}: workloads must be non-empty strings") unless workloads.any? && workloads.all? { |value| value.is_a?(String) && !value.empty? }
  end

  # The only key material a contract may hold, both public halves. encryptionRecipient belongs to this
  # server's SSH_PRIVATE_KEY: producers encrypt their secret envelopes to it. recoveryRecipient belongs
  # to a key its owner keeps outside GitHub and every server: Export workload state seals copies to it.
  %w[encryptionRecipient recoveryRecipient].each do |field|
    recipient = spec[field]
    next if recipient.nil?

    abort("#{path}: #{field} must be one ssh-ed25519 public key") unless
      recipient.is_a?(String) && recipient.match?(%r{\Assh-ed25519 [A-Za-z0-9+/]{68}\z})
  end

  servers[name] = contract
end
abort("server contracts: at least one server is required") if servers.empty?
# GitHub holds the private half of every server's own key: a recovery copy must not open with one.
server_keys = servers.values.filter_map { |server| server.dig("spec", "encryptionRecipient") }
servers.each do |name, server|
  abort("server #{name}: recoveryRecipient must not be a server's own key") if
    server_keys.include?(server.dig("spec", "recoveryRecipient"))
end

services = {}
Dir.glob(SERVICE_GLOB).sort.each do |path|
  contract = load_yaml(path)
  abort("#{path}: unsupported apiVersion") unless contract["apiVersion"] == "infra.nilx.one/v1"
  abort("#{path}: unsupported kind") unless contract["kind"] == "WorkloadContract"

  metadata = fetch!(contract, "metadata", path)
  name = fetch!(metadata, "name", path)
  owner = fetch!(metadata, "owner", path)
  abort("#{path}: duplicate service id #{name}") if services.key?(name)

  spec = fetch!(contract, "spec", path)
  runtime = spec["runtime"] || { "kind" => "container" }
  runtime_kind = runtime["kind"]
  abort("#{path}: runtime.kind must be container or systemd-release") unless %w[container systemd-release].include?(runtime_kind)

  if runtime_kind == "container"
    abort("#{path}: network must be the network of an edge") unless edge_networks.include?(spec["network"])

    aliases = Array(fetch!(spec, "aliases", path))
    abort("#{path}: aliases must be non-empty strings") unless aliases.any? && aliases.all? { |value| value.is_a?(String) && !value.empty? }

    deployment = fetch!(spec, "deployment", path)
    abort("#{path}: deployment must be test or production") unless %w[test production].include?(deployment)

    port = fetch!(spec, "port", path)
    abort("#{path}: port must be between 1 and 65535") unless port.is_a?(Integer) && port.between?(1, 65_535)
    expected_default_port = deployment == "test" ? 1703 : 1927
    expected_port = %w[market-bot-test market-api-development].include?(name) ? 10000 : expected_default_port
    abort("#{path}: #{deployment} workload must use port #{expected_port}") unless port == expected_port

    health_kind = spec["healthKind"] || "http"
    abort("#{path}: healthKind must be http, tcp, process or container") unless %w[http tcp process container].include?(health_kind)
    if health_kind == "http"
      health = fetch!(spec, "health", path)
      abort("#{path}: health must start with /") unless health.is_a?(String) && health.start_with?("/")
    elsif spec.key?("health")
      abort("#{path}: a non-http health check takes no health path")
    end

    command = runtime["command"] || []
    abort("#{path}: runtime.command must be a safe argv array") unless
      command.is_a?(Array) && command.length <= 16 &&
      command.all? { |arg| arg.is_a?(String) && arg.match?(/\A[A-Za-z0-9_.\/-]+\z/) }
    abort("#{path}: process health requires an explicit command") if health_kind == "process" && command.empty?

    image = runtime["image"]
    unless image.nil?
      abort("#{path}: runtime.image must be an image reference with a tag or a digest") unless image.is_a?(String) && image.match?(IMAGE_PATTERN)
    end

    environment = runtime["environment"] || []
    abort("#{path}: runtime.environment must be an array") unless environment.is_a?(Array)
    environment.each do |entry|
      abort("#{path}: runtime.environment entries must be KEY=VALUE strings") unless entry.is_a?(String) && entry.match?(%r{\A[A-Z][A-Z0-9_]*=[A-Za-z0-9_./:@+,-]*\z})
    end

    labels = runtime["labels"] || []
    abort("#{path}: runtime.labels must be an array") unless labels.is_a?(Array)
    labels.each do |entry|
      abort("#{path}: runtime.labels entries must be KEY=VALUE strings") unless entry.is_a?(String) && entry.match?(%r{\A[a-z0-9][a-z0-9_.-]*=[A-Za-z0-9_./:@+-]+\z})
    end

    volumes = runtime["volumes"] || []
    abort("#{path}: runtime.volumes must be an array") unless volumes.is_a?(Array)
    volumes.each do |entry|
      abort("#{path}: runtime.volumes entries must be SOURCE:TARGET strings") unless entry.is_a?(String) && entry.match?(%r{\A[a-z0-9][a-z0-9_.-]*:/[A-Za-z0-9_./-]+(?::ro|:rw)?\z})
    end

    # Secrets are named, never written: ENV_NAME=SECRET_NAME, the value coming from the target
    # server's GitHub Environment at deployment.
    secrets = runtime["secrets"] || []
    abort("#{path}: runtime.secrets must be an array") unless secrets.is_a?(Array)
    plain_names = environment.map { |entry| entry.split("=", 2).first }
    secret_names = secrets.map do |entry|
      match = entry.is_a?(String) && SECRET_MAPPING_PATTERN.match(entry)
      abort("#{path}: runtime.secrets entries must be ENV_NAME=SECRET_NAME") unless match
      match[1]
    end
    abort("#{path}: runtime.secrets sets a variable twice") unless secret_names.uniq.length == secret_names.length
    overlap = secret_names & plain_names
    abort("#{path}: #{overlap.join(', ')} is both a plain and a secret variable") unless overlap.empty?
    prepare_env = runtime["prepareEnv"]
    unless prepare_env.nil?
      valid_prepare_env = prepare_env.is_a?(String) &&
                          prepare_env.match?(%r{\A[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\z}) &&
                          prepare_env.split("/").none? { |segment| segment == "." || segment == ".." }
      abort("#{path}: runtime.prepareEnv must be a relative path inside the source repository") unless valid_prepare_env
      abort("#{path}: metadata.owner must be owner/name when runtime.prepareEnv is set") unless
        owner.is_a?(String) && owner.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})
    end

    if secrets.any? && prepare_env
      abort("#{path}: runtime.secrets and runtime.prepareEnv are mutually exclusive")
    end

    # prepareEnvSecrets: the runtime.env the workload's own prepareEnv writes on the host is its
    # secret environment, injected into the container. The script generates and keeps the values
    # itself, so no GitHub Environment and no envelope holds them. nilxone-identity is injected
    # by name; any other workload opts in here.
    prepare_secrets = runtime["prepareEnvSecrets"]
    unless prepare_secrets.nil?
      abort("#{path}: runtime.prepareEnvSecrets must be true or false") unless [true, false].include?(prepare_secrets)
      abort("#{path}: runtime.prepareEnvSecrets needs runtime.prepareEnv, whose runtime.env it injects") if prepare_secrets && !prepare_env
    end

    # Diagnostics: the producer may ask for a read-only, counts-only summary of this workload's logs
    # (Relay diagnostics, docs/producer-diagnostics.md). Opting in is a reviewed contract change.
    diagnostics = spec["diagnostics"]
    unless diagnostics.nil?
      abort("#{path}: diagnostics must be a mapping") unless diagnostics.is_a?(Hash)
      unknown = diagnostics.keys - %w[logs]
      abort("#{path}: unknown diagnostics keys #{unknown.join(', ')}") unless unknown.empty?
      abort("#{path}: diagnostics.logs must be true") unless diagnostics["logs"] == true
      abort("#{path}: diagnostics need a container runtime") unless runtime["kind"].nil? || runtime["kind"] == "container"
    end

    # Jobs: fixed commands a named requester may ask infra to run in this workload's container
    # (Relay jobs, docs/producer-jobs.md). Declaring one is a reviewed contract change.
    jobs = spec["jobs"]
    unless jobs.nil?
      abort("#{path}: jobs must be a non-empty mapping") unless jobs.is_a?(Hash) && !jobs.empty?
      abort("#{path}: jobs need a container runtime") unless runtime["kind"].nil? || runtime["kind"] == "container"
      jobs.each do |job_name, job|
        problems = ProducerJobs.errors(job_name, job)
        abort("#{path}: #{problems.first}") unless problems.empty?
      end
    end

    # Automatic delivery: infra deploys the producer's verified branch head on its own.
    delivery = spec["delivery"]
    unless delivery.nil?
      abort("#{path}: delivery must be a mapping") unless delivery.is_a?(Hash)
      unknown = delivery.keys - %w[image branch signerWorkflow envelope mode tagPrefix after]
      abort("#{path}: unknown delivery keys #{unknown.join(', ')}") unless unknown.empty?
      # An explicit manual mode allows staged production contracts without an
      # automatic scheduled deployment. Omitted mode retains the existing behavior.
      mode = delivery.fetch("mode", "automatic")
      abort("#{path}: delivery.mode must be automatic or manual") unless %w[automatic manual].include?(mode)
      abort("#{path}: delivery conflicts with a contract-pinned runtime.image") unless image.nil?
      # The producer publishes in its own organization: under the repository's name, or, for a
      # repository that delivers more than one workload, under another package name there. The
      # name only locates the image; Reconcile deliveries trusts it only when its provenance
      # verifies for exactly this owner repository and signer workflow, so no other repository
      # can sign for it.
      organization = owner.downcase.split("/", 2).first
      image_ref = delivery["image"]
      own_image = image_ref == "ghcr.io/#{owner.downcase}" ||
                  (image_ref.is_a?(String) && image_ref.match?(%r{\Aghcr\.io/#{Regexp.escape(organization)}/[a-z0-9][a-z0-9._-]{0,99}\z}))
      abort("#{path}: delivery.image must be ghcr.io/#{owner.downcase} or another package of ghcr.io/#{organization}/") unless own_image
      abort("#{path}: delivery.branch must be a branch name") unless delivery["branch"].is_a?(String) && delivery["branch"].match?(%r{\A[A-Za-z0-9._/-]+\z})
      abort("#{path}: delivery.signerWorkflow must be .github/workflows/<file>.yml") unless delivery["signerWorkflow"].is_a?(String) && delivery["signerWorkflow"].match?(%r{\A\.github/workflows/[A-Za-z0-9._-]+\.ya?ml\z})

      prefix = delivery.fetch("tagPrefix", "")
      abort("#{path}: invalid delivery.tagPrefix") unless prefix.is_a?(String) && (prefix.empty? || prefix.match?(/\A[a-z0-9][a-z0-9._-]{0,30}-\z/))

      # delivery.envelope: the names a producer's `<sha>.secrets` envelope carries for a workload
      # whose runtime.prepareEnv consumes it (nilxone-identity). Contracts that map secrets with
      # runtime.secrets name them there instead; the two never combine, because the deploy script
      # takes either WORKLOAD_SECRET_ENV or WORKLOAD_SECRET_ENV_FILE (runtime.secrets with prepareEnv is
      # already refused above, and the envelope requires prepareEnv).
      envelope = delivery["envelope"]
      unless envelope.nil?
        abort("#{path}: delivery.envelope must be a non-empty array of NAMES") unless
          envelope.is_a?(Array) && !envelope.empty? && envelope.all? { |name| name.is_a?(String) && name.match?(/\A[A-Z][A-Z0-9_]*\z/) }
        abort("#{path}: delivery.envelope names a variable twice") unless envelope.uniq.length == envelope.length
        abort("#{path}: delivery.envelope needs runtime.prepareEnv, which consumes it") unless prepare_env
        abort("#{path}: delivery.envelope and runtime.prepareEnvSecrets are mutually exclusive") if prepare_secrets
        abort("#{path}: GHCR_ credentials never travel in a producer envelope") if envelope.any? { |name| name.start_with?("GHCR_") }
        # The host keeps these. Copying them into a GitHub Environment would let a wrong value
        # lock out every password, end every session and lose every stored GitHub token.
        server_owned = %w[NATIVE_AUTH_SECRET PASSWORD_PEPPER GITHUB_EVIDENCE_ENCRYPTION_KEY]
        abort("#{path}: delivery.envelope must not carry server-owned #{(envelope & server_owned).join(', ')}") unless (envelope & server_owned).empty?
      end
    end
  else
    repository = fetch!(spec, "repository", path)
    abort("#{path}: repository must be owner/name") unless repository.is_a?(String) && repository.match?(/\A[a-zA-Z0-9_.-]+\/[a-zA-Z0-9_.-]+\z/)
    abort("#{path}: release repository must match metadata.owner") unless repository == owner

    deployment_path = fetch!(runtime, "deploymentPath", path)
    abort("#{path}: deploymentPath must be absolute") unless deployment_path.is_a?(String) && deployment_path.start_with?("/")

    service_name = fetch!(runtime, "service", path)
    abort("#{path}: service must be a systemd unit name") unless service_name.is_a?(String) && service_name.match?(/\A[a-zA-Z0-9@_.:-]+\.service\z/)

    retention = fetch!(runtime, "releaseRetention", path)
    abort("#{path}: releaseRetention must be between 1 and 100") unless retention.is_a?(Integer) && retention.between?(1, 100)

    post_activate = fetch!(runtime, "postActivateCommand", path)
    abort("#{path}: postActivateCommand must be a non-empty string") unless post_activate.is_a?(String) && !post_activate.strip.empty?
  end

  services[name] = contract
end

# Infrastructure owns both edges; products do not cross between them.
# Only explicit infrastructure-owned and legacy product repository exceptions are allowed.
# A workload contract may name its server (spec.placement.target): edge-dev-1 carries the Prism
# chain, its bot, the 0x1 product and production Market that way, and infrastructure-owned
# workloads must name theirs. The server's own list must agree, so a move needs both contracts.
def expected_target_for(owner, workload, declared)
  return declared if declared
  return "edge-prod-1" if owner.start_with?("nilx-one/", "0xda-market/")
  return "edge-prod-2" if owner.start_with?("aiaiaiai-org/") && owner != "aiaiaiai-org/infra"

  abort("workload #{workload}: undeclared infrastructure-owned placement") if owner == "aiaiaiai-org/infra"

  abort("workload #{workload}: unknown product owner #{owner}")
end

services.each do |name, service|
  placement = service.dig("spec", "placement")
  next if placement.nil?

  abort("workload #{name}: placement must be a mapping with only target") unless placement.is_a?(Hash) && placement.keys == ["target"]
  abort("workload #{name}: placement.target names unknown server #{placement['target']}") unless servers.key?(placement["target"])
end

# delivery.after: what must be delivered first. Only delivered workloads, never itself, no cycle.
services.each do |name, service|
  after = service.dig("spec", "delivery", "after")
  next if after.nil?

  abort("workload #{name}: delivery.after must be a non-empty list of workload names") unless
    after.is_a?(Array) && after.any? && after.all? { |entry| entry.is_a?(String) && !entry.empty? }
  abort("workload #{name}: delivery.after names a workload twice") unless after.uniq.length == after.length
  after.each do |dependency|
    abort("workload #{name}: delivery.after names itself") if dependency == name
    other = services[dependency] || abort("workload #{name}: delivery.after names unknown workload #{dependency}")
    abort("workload #{name}: delivery.after names #{dependency}, which has no delivery") unless other.dig("spec", "delivery")
  end
end
visiting = {}
visited = {}
visit = lambda do |name, path|
  abort("delivery.after cycle: #{(path + [name]).join(' -> ')}") if visiting[name]
  next if visited[name]

  visiting[name] = true
  Array(services.dig(name, "spec", "delivery", "after")).each { |dependency| visit.call(dependency, path + [name]) }
  visiting.delete(name)
  visited[name] = true
end
services.each_key { |name| visit.call(name, []) }

# Where each workload runs: exactly one server places it.
placed_on = {}
servers.each do |server_name, server|
  Array(server.dig("spec", "workloads")).each do |workload|
    abort("server #{server_name}: unknown workload #{workload}") unless services.key?(workload)
    abort("workload #{workload} is placed on more than one server") if placed_on.key?(workload)
    owner = services.fetch(workload).dig("metadata", "owner")
    declared = services.fetch(workload).dig("spec", "placement", "target")
    expected_target = expected_target_for(owner, workload, declared)
    abort("workload #{workload} (#{owner}) belongs on #{expected_target}, not #{server_name}") unless server_name == expected_target
    placed_on[workload] = server_name
  end
end
services.each_key do |workload|
  abort("workload #{workload} is not placed on any server") unless placed_on.key?(workload)
end

# A package's `<sha>.secrets` envelope is the one envelope for that commit. Workloads may share
# a package (one client image for several hosts) only when none of them takes secrets from it.
delivered_images = services.filter_map do |workload, service|
  delivery = service.dig("spec", "delivery")
  [[delivery.fetch("image"), delivery.fetch("tagPrefix", "")], workload] if delivery
end
delivered_images.group_by(&:first).each do |(image, prefix), entries|
  next if entries.length == 1
  next if entries.none? do |(_, workload)|
    service = services.fetch(workload)
    (!service.dig("spec", "runtime", "secretsFrom") && Array(service.dig("spec", "runtime", "secrets")).any?) || Array(service.dig("spec", "delivery", "envelope")).any?
  end

  abort("delivery.image #{image} tag prefix #{prefix.inspect} carries secrets but is delivered by more than one workload: #{entries.map(&:last).join(', ')}")
end

# Infra holds no product secret. A delivered workload that names secrets receives them only in
# the producer's envelope, encrypted to its server's public key, so that server must publish one.
services.each do |workload, service|
  delivery = service.dig("spec", "delivery")
  next if delivery.nil? || (Array(service.dig("spec", "runtime", "secrets")).empty? && Array(delivery["envelope"]).empty?)

  server = placed_on.fetch(workload)
  next if servers.fetch(server).dig("spec", "encryptionRecipient")

  abort("workload #{workload}: delivered with secrets, but server #{server} has no encryptionRecipient")
end

# runtime.secretsFrom: a workload without a producer of its own (a database pinned by digest)
# takes a subset of another workload's envelope, so its secrets still never live in infra.
services.each do |workload, service|
  from = service.dig("spec", "runtime", "secretsFrom")
  next if from.nil?

  mapped = Array(service.dig("spec", "runtime", "secrets")).map { |entry| entry.split("=", 2).last }
  abort("workload #{workload}: secretsFrom needs runtime.secrets") if mapped.empty?
  abort("workload #{workload}: secretsFrom cannot also publish its own envelope") if service.dig("spec", "delivery", "envelope")
  producer = services[from] || abort("workload #{workload}: secretsFrom names unknown workload #{from}")
  abort("workload #{workload}: secretsFrom #{from} requires a delivery producer") if producer.dig("spec", "delivery").nil?
  abort("workload #{workload}: secretsFrom cannot chain through another consumer") if producer.dig("spec", "runtime", "secretsFrom")
  abort("workload #{workload}: secretsFrom #{from} must run on the same server") unless placed_on.fetch(from) == placed_on.fetch(workload)
  offered = Array(producer.dig("spec", "runtime", "secrets")).map { |entry| entry.split("=", 2).last }
  missing = mapped - offered
  abort("workload #{workload}: #{from}'s envelope does not carry #{missing.join(', ')}") unless missing.empty?
end

edge_on_server = {}
route_count = 0
edges.each do |edge_name, edge|
  path = edge.fetch("path")
  spec = edge.fetch("spec")
  network_name = spec.dig("network", "name")

  placement = fetch!(spec, "placement", path)
  target_name = fetch!(placement, "target", path)
  target = servers[target_name] || abort("#{path}: unknown server target #{target_name}")
  abort("#{path}: server #{target_name} is still provisioning") if target.dig("spec", "state") == "provisioning"
  abort("#{path}: server #{target_name} already has an edge") if edge_on_server.key?(target_name)
  edge_on_server[target_name] = edge_name
  abort("#{path}: server #{target_name} must use edgeNetwork #{network_name}") unless target.dig("spec", "edgeNetwork") == network_name

  entrypoint = fetch!(spec, "entrypoint", path)
  entrypoint_ports = Array(fetch!(entrypoint, "ports", path))
  missing_ports = entrypoint_ports - Array(target.dig("spec", "publicPorts"))
  abort("#{path}: target #{target_name} is missing ports #{missing_ports.join(', ')}") unless missing_ports.empty?

  routes = Array(spec["routes"])
  abort("#{path}: routes must not be empty") if routes.empty?

  seen_routes = {}
  routes.each do |route|
    route_id = fetch!(route, "id", path)
    service_id = fetch!(route, "service", path)
    service = services[service_id] || abort("#{path}: route #{route_id}: unknown service #{service_id}")
    host = fetch!(route, "host", path)
    prefix = fetch!(route, "pathPrefix", path)
    key = [host, prefix]
    abort("#{path}: route #{route_id}: duplicate host/path #{key.join}") if seen_routes[key]
    seen_routes[key] = true

    # An edge routes only to workloads on its own server, in its own network.
    abort("#{path}: route #{route_id}: #{service_id} is not placed on #{target_name}") unless placed_on[service_id] == target_name
    abort("#{path}: route #{route_id}: #{service_id} is not in network #{network_name}") unless service.dig("spec", "network") == network_name

    upstream = fetch!(route, "upstream", path)
    alias_name, port_text = upstream.split(":", 2)
    expected_aliases = Array(service.dig("spec", "aliases"))
    expected_port = service.dig("spec", "port").to_s

    abort("#{path}: route #{route_id}: upstream alias #{alias_name} is not declared") unless expected_aliases.include?(alias_name)
    abort("#{path}: route #{route_id}: upstream port #{port_text} must be #{expected_port}") unless port_text == expected_port
    abort("#{path}: route #{route_id}: pathPrefix must start with /") unless prefix.start_with?("/")
    abort("#{path}: route #{route_id}: health must start with /") unless fetch!(route, "health", path).start_with?("/")
    unknown = route.keys - %w[id host pathPrefix stripPrefix service upstream health redirectBare]
    abort("#{path}: route #{route_id}: unknown keys #{unknown.join(', ')}") unless unknown.empty?
    abort("#{path}: route #{route_id}: stripPrefix must be true or false") unless [nil, true, false].include?(route["stripPrefix"])
    if route.key?("redirectBare")
      abort("#{path}: route #{route_id}: redirectBare must be true or false") unless [true, false].include?(route["redirectBare"])
      abort("#{path}: route #{route_id}: redirectBare needs a /prefix/ other than /") if
        route["redirectBare"] && (prefix == "/" || !prefix.end_with?("/"))
    end
    route_count += 1
  end
end

# A container joins the network of the edge on its server.
services.each do |name, service|
  runtime = service.dig("spec", "runtime") || { "kind" => "container" }
  next unless runtime["kind"] == "container"

  server_name = placed_on[name]
  next if server_name.nil?

  edge_name = edge_on_server[server_name] || abort("workload #{name}: server #{server_name} has no edge for its network")
  expected = edges.dig(edge_name, "spec", "network", "name")
  abort("workload #{name}: network must be #{expected}, the network of #{edge_name} on #{server_name}") unless service.dig("spec", "network") == expected
end

puts("validated #{edges.length} edges, #{servers.length} servers, #{services.length} workload contracts, and #{route_count} edge routes")
