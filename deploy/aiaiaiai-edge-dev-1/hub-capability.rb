# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# Runs INSIDE the prism-hub container (`bin/rails runner`), read from stdin by hub-capability.sh.
# HUB_CAPABILITY_MODE selects one step, so that widening and narrowing a product's rights are never one action:
#
#   show     print the product's capabilities; changes nothing
#   grant    give the product one capability it does not have yet; repeating it is harmless
#   revoke   take one capability back; repeating it is harmless
#
# It acts only on an active service principal that is bound to the named product (`ais_client_id`),
# only on a capability the hub knows, and never creates a principal: a missing or disabled one stops it.
# Everything it prints is the principal's identifier and its capabilities, never a credential.

mode = ENV.fetch("HUB_CAPABILITY_MODE")
product = ENV.fetch("HUB_CAPABILITY_PRODUCT")
capability = ENV.fetch("HUB_CAPABILITY")

abort("mode must be show, grant or revoke") unless %w[show grant revoke].include?(mode)
abort("the product is not a valid product id") unless PrismHub::Adapters::ActiveRecordServicePrincipalRepository::PRODUCT_ID_PATTERN.match?(product)
abort("the hub does not know that capability") unless PrismHub::Domain::Capabilities::ALL.include?(capability)

principal = PrismHub::Adapters::ActiveRecordRecords::ServicePrincipal.find_by(ais_client_id: product)
abort("no service principal is bound to #{product}") unless principal
abort("the principal bound to #{product} is not active") unless principal.status == "active"

::ActiveRecord::Base.transaction do
  case mode
  when "grant" then principal.capability_grants.find_or_create_by!(capability: capability)
  when "revoke" then principal.capability_grants.where(capability: capability).destroy_all
  end
end

capabilities = principal.capability_grants.reload.map(&:capability).sort
puts "PRINCIPAL=#{principal.identifier}"
puts "CAPABILITIES=#{capabilities.join(",")}"
puts "HAS_#{capability.tr(":", "_").upcase}=#{capabilities.include?(capability)}"
