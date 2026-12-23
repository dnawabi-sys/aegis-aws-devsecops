# Rule 6: every taggable resource carries the tags used for cost reports and ownership.
package terraform.tags

import data.lib.plan
import rego.v1

required_tags := {"Project", "Environment", "ManagedBy"}

deny contains msg if {
	some r in plan.resources_after
	"tags_all" in object.keys(r.after) # only resources that support tags
	not plan.is_unknown(r, "tags_all")
	tags := plan.get(r, "tags_all", {})
	missing := required_tags - {key | some key, _ in tags}
	count(missing) > 0
	msg := sprintf("%s: missing required tags %v", [r.address, sort(missing)])
}
