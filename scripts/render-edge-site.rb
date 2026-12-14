#!/usr/bin/env ruby
# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

# Usage: ruby scripts/render-edge-site.rb <edge> <host> > <host>.site
# Writes the site file deploy/aiaiaiai-edge-dev-1/route-site.sh validates and activates.

require_relative "lib/edge_site"

abort("usage: render-edge-site.rb <edge> <host>") unless ARGV.length == 2
print EdgeSite.site(EdgeSite.edge(ARGV[0]), ARGV[1])
