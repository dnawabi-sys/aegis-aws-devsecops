# Rules 7 and 8: nothing is open to the internet, and nothing creates a path to it.
package terraform.network

import data.lib.plan
import rego.v1

open_cidrs := {"0.0.0.0/0", "::/0"}

internet_path_types := {
	"aws_internet_gateway",
	"aws_internet_gateway_attachment",
	"aws_egress_only_internet_gateway",
	"aws_nat_gateway",
	"aws_eip",
	"aws_eip_association",
}

# ---------- Rule 7: no ingress from anywhere ----------

deny contains msg if {
	some r in plan.resources("aws_vpc_security_group_ingress_rule")
	some attr in ["cidr_ipv4", "cidr_ipv6"]
	plan.get(r, attr, "") in open_cidrs
	msg := sprintf("%s: security groups must not allow ingress from %s", [r.address, r.after[attr]])
}

deny contains msg if {
	some r in plan.resources("aws_security_group")
	some rule in plan.get(r, "ingress", [])
	some cidr in array.concat(object.get(rule, "cidr_blocks", []), object.get(rule, "ipv6_cidr_blocks", []))
	cidr in open_cidrs
	msg := sprintf("%s: security groups must not allow ingress from %s", [r.address, cidr])
}

deny contains msg if {
	some r in plan.resources("aws_security_group_rule")
	r.after.type == "ingress"
	some cidr in array.concat(plan.get(r, "cidr_blocks", []), plan.get(r, "ipv6_cidr_blocks", []))
	cidr in open_cidrs
	msg := sprintf("%s: security groups must not allow ingress from %s", [r.address, cidr])
}

# The default security group must stay empty so nothing can use it by accident.
deny contains msg if {
	some r in plan.resources("aws_default_security_group")
	some direction in ["ingress", "egress"]
	count(plan.get(r, direction, [])) > 0
	msg := sprintf("%s: the default security group must have no %s rules", [r.address, direction])
}

# ---------- Rule 8: no route to the internet ----------

deny contains msg if {
	some r in plan.resources_after
	r.type in internet_path_types
	msg := sprintf("%s: %s creates an internet path; this design has none", [r.address, r.type])
}

deny contains msg if {
	some r in plan.resources("aws_route")
	some attr in ["destination_cidr_block", "destination_ipv6_cidr_block"]
	plan.get(r, attr, "") in open_cidrs
	msg := sprintf("%s: default routes (%s) are not allowed", [r.address, r.after[attr]])
}

deny contains msg if {
	some r in plan.resources("aws_route_table")
	some route in plan.get(r, "route", [])
	some attr in ["cidr_block", "ipv6_cidr_block"]
	object.get(route, attr, "") in open_cidrs
	msg := sprintf("%s: default routes (%s) are not allowed", [r.address, route[attr]])
}

deny contains msg if {
	some r in plan.resources("aws_subnet")
	r.after.map_public_ip_on_launch == true
	msg := sprintf("%s: subnets must not assign public IPs", [r.address])
}
