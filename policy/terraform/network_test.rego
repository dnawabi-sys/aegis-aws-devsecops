package terraform.network_test

import data.lib.testing
import data.terraform.network
import rego.v1

one(type, after) := testing.plan([testing.change(type, "x", after)])

test_https_egress_to_prefix_list_passes if {
	plan := one("aws_vpc_security_group_egress_rule", {"prefix_list_id": "pl-02cd2c6b", "from_port": 443, "to_port": 443})
	count(network.deny) == 0 with input as plan
}

test_ingress_rule_from_anywhere_is_denied if {
	denies := network.deny with input as one("aws_vpc_security_group_ingress_rule", {"cidr_ipv4": "0.0.0.0/0", "from_port": 22, "to_port": 22})
	count(denies) == 1
}

test_ipv6_ingress_from_anywhere_is_denied if {
	denies := network.deny with input as one("aws_vpc_security_group_ingress_rule", {"cidr_ipv6": "::/0"})
	count(denies) == 1
}

test_ingress_from_a_private_range_passes if {
	count(network.deny) == 0 with input as one("aws_vpc_security_group_ingress_rule", {"cidr_ipv4": "10.20.0.0/16"})
}

test_inline_open_ingress_is_denied if {
	sg := {"ingress": [{"cidr_blocks": ["0.0.0.0/0"], "ipv6_cidr_blocks": [], "from_port": 443, "to_port": 443}]}
	denies := network.deny with input as one("aws_security_group", sg)
	count(denies) == 1
}

test_legacy_open_ingress_rule_is_denied if {
	rule := {"type": "ingress", "cidr_blocks": ["0.0.0.0/0"], "ipv6_cidr_blocks": null}
	denies := network.deny with input as one("aws_security_group_rule", rule)
	count(denies) == 1
}

test_empty_default_security_group_passes if {
	count(network.deny) == 0 with input as one("aws_default_security_group", {"ingress": [], "egress": []})
}

test_default_security_group_with_rules_is_denied if {
	denies := network.deny with input as one("aws_default_security_group", {"ingress": [], "egress": [{"cidr_blocks": ["0.0.0.0/0"]}]})
	some msg in denies
	contains(msg, "egress")
}

test_internet_gateway_is_denied if {
	denies := network.deny with input as one("aws_internet_gateway", {"vpc_id": "vpc-1"})
	some msg in denies
	contains(msg, "internet path")
}

test_nat_gateway_is_denied if {
	denies := network.deny with input as one("aws_nat_gateway", {"subnet_id": "subnet-1"})
	count(denies) == 1
}

test_default_route_is_denied if {
	denies := network.deny with input as one("aws_route", {"destination_cidr_block": "0.0.0.0/0", "gateway_id": "igw-1"})
	count(denies) == 1
}

test_inline_default_route_is_denied if {
	denies := network.deny with input as one("aws_route_table", {"route": [{"cidr_block": "0.0.0.0/0", "gateway_id": "igw-1"}]})
	count(denies) == 1
}

test_route_table_with_no_routes_passes if {
	count(network.deny) == 0 with input as one("aws_route_table", {"route": []})
}

test_public_subnet_is_denied if {
	denies := network.deny with input as one("aws_subnet", {"map_public_ip_on_launch": true})
	some msg in denies
	contains(msg, "public IPs")
}

test_deleted_internet_gateway_is_fine if {
	plan := testing.plan([{
		"address": "aws_internet_gateway.old", "mode": "managed", "type": "aws_internet_gateway",
		"change": {"actions": ["delete"], "after": null, "after_unknown": {}},
	}])
	count(network.deny) == 0 with input as plan
}
