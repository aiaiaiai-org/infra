#!/usr/bin/env ruby
# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

require "minitest/autorun"
require_relative "check-market-host-routes"

class MarketHostRoutesTest < Minitest::Test
  CADDYFILE = File.read(File.expand_path("../deploy/edge/Caddyfile", __dir__), encoding: "UTF-8")

  def violations(text) = MarketHostRoutes.violations(text)

  def test_the_deployed_caddyfile_keeps_the_rule
    assert_empty violations(CADDYFILE)
  end

  def test_another_route_claiming_a_bot_prefix_is_refused
    claimed = CADDYFILE.sub("@market_web path / /assets/*", "@market_web path / /bot/hello /assets/*")
    refute_equal CADDYFILE, claimed
    assert_match(%r{claims a reserved prefix.*/bot/hello}, violations(claimed).join)
    test_path = CADDYFILE.sub("@market_web path / /assets/*", "@market_web path /bot-test /assets/*")
    assert_match(/claims a reserved prefix/, violations(test_path).join)
  end

  def test_a_bot_route_after_a_broader_handle_is_refused
    block = CADDYFILE[%r{\thandle_path /bot/\* \{.*?\n\t\}\n\n}m]
    moved = CADDYFILE.sub(block, "").sub("\thandle {\n", "#{block}\thandle {\n")
    refute_equal CADDYFILE, moved
    assert_includes violations(moved), "the bot routes must come before every other handle"
  end

  def test_a_bot_route_to_the_wrong_upstream_or_missing_is_refused
    wrong = CADDYFILE.sub("reverse_proxy market-bot-production:1927", "reverse_proxy market-api-production:1927")
    assert_includes violations(wrong), "/bot/* must reverse_proxy market-bot-production:1927"
    gone = CADDYFILE.sub(%r{\thandle_path /bot-test/\* \{.*?\n\t\}\n\n}m, "")
    assert_includes violations(gone), "/bot-test/* is not routed by its own handle_path"
  end

  def test_similar_looking_paths_that_are_not_the_prefix_are_allowed
    free = CADDYFILE.sub("@market_web path / /assets/*", "@market_web path / /botanica /assets/*")
    assert_empty violations(free)
  end

  def test_a_file_without_the_market_site_is_refused
    assert_equal ["no Market site block (MARKET_DOMAIN)"], violations("example.com {\n}\n")
  end
end
