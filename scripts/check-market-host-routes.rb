#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# The Market host serves several things on one name. This keeps one rule true of its Caddy site block:
# `/bot/*` and `/bot-test/*` belong to the Market bots, are matched before anything else, and no other
# route may claim those prefixes. Everything the bots do not own stays with the host's other services.
module MarketHostRoutes
  RESERVED = {
    "/bot" => "market-bot-production:1927",
    "/bot-test" => "market-bot-development:10000"
  }.freeze
  RESERVED_HEAD = %r{\Ahandle_path (/bot(?:-test)?)/\* \{\z}
  CLAIM = %r{(?<![\w.-])/bot(?:-test)?(?:[/*]|(?![\w-]))}

  module_function

  # Reasons the site block breaks the rule; empty when it keeps it.
  def violations(caddyfile)
    block = site_block(caddyfile) or return ["no Market site block (MARKET_DOMAIN)"]
    reserved, others = split(block)
    problems = []
    RESERVED.each do |prefix, upstream|
      body = reserved[prefix]
      problems << "#{prefix}/* is not routed by its own handle_path" unless body
      problems << "#{prefix}/* must reverse_proxy #{upstream}" if body && !body.include?("reverse_proxy #{upstream}")
    end
    others.each { |line| problems << "another route claims a reserved prefix: #{line}" if line.match?(CLAIM) }
    problems << "the bot routes must come before every other handle" unless bots_first?(block)
    problems
  end

  # The text between the braces of the first site whose address is the Market domain.
  def site_block(caddyfile)
    lines = caddyfile.lines
    start = lines.index { |line| line.start_with?("{$MARKET_DOMAIN") && line.rstrip.end_with?("{") } or return
    depth = 0
    body = []
    lines[start..].each_with_index do |line, index|
      depth += line.count("{") - line.count("}")
      return body.join if depth.zero? && index.positive?

      body << line if index.positive?
    end
    nil
  end

  # [{prefix => text of that reserved handle_path}, lines of everything else that is not a comment].
  def split(block)
    reserved = {}
    others = []
    current = nil
    depth = 0
    block.each_line do |raw|
      line = raw.strip
      next if line.empty? || line.start_with?("#")

      if depth.zero? && (head = RESERVED_HEAD.match(line))
        current = head[1]
        reserved[current] = +""
      end
      if current
        reserved[current] << "#{line}\n"
      else
        others << line
      end
      depth += line.count("{") - line.count("}")
      current = nil if depth.zero? && current
    end
    [reserved, others]
  end

  # Caddy tries `handle` blocks in file order, so a broader one above a bot route would swallow it.
  def bots_first?(block)
    heads = block.lines.map(&:strip).select { |line| line.match?(/\Ahandle(_path)?\b/) }
    seen = heads.first(RESERVED.size)
    seen.size == RESERVED.size && seen.all? { |line| line.match?(RESERVED_HEAD) }
  end
end

if $PROGRAM_NAME == __FILE__
  path = File.expand_path("../deploy/edge/Caddyfile", __dir__)
  problems = MarketHostRoutes.violations(File.read(path, encoding: "UTF-8"))
  problems.each { |problem| warn "Market host routes: #{problem}" }
  abort unless problems.empty?
  puts "Market host routes: /bot and /bot-test are reserved for the Market bots."
end
