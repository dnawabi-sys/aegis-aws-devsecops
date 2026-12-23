# Helpers for reading `terraform show -json <planfile>` output.
package lib.plan

import rego.v1

# Every managed resource as it will look after apply. Resources being deleted are skipped;
# unchanged ("no-op") resources are kept, so existing infrastructure is checked too.
resources_after contains r if {
	some rc in input.resource_changes
	rc.mode == "managed"
	rc.change.actions != ["delete"]
	r := {
		"address": rc.address,
		"type": rc.type,
		"after": object.get(rc.change, "after", {}),
		"unknown": object.get(rc.change, "after_unknown", {}),
	}
}

resources(type) := {r | some r in resources_after; r.type == type}

# True when Terraform can't know an attribute until apply (an ID or ARN AWS assigns).
# Rules skip unknown values instead of failing on them.
is_unknown(r, attr) if r.unknown[attr] == true

# The value of an attribute, or the default when it's missing or null.
get(r, attr, default_value) := value if {
	value := r.after[attr]
	value != null
} else := default_value

# IAM JSON allows a single value or a list in most fields.
as_array(x) := x if is_array(x)

as_array(x) := [x] if not is_array(x)
