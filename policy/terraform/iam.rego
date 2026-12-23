# IAM guardrails for workload stacks (envs/*). The bootstrap stack's admin-created roles
# (the CI roles themselves) are out of scope: these rules run on env plans only.
package terraform.iam

import data.lib.plan
import rego.v1

boundary_pattern := `^arn:aws[a-z-]*:iam::[0-9]{12}:policy/[a-z0-9-]+-workload-boundary$`

workload_path_pattern := `^/[a-z0-9-]+/workload/$`

policy_types := {"aws_iam_role_policy", "aws_iam_policy", "aws_iam_user_policy", "aws_iam_group_policy"}

# Rule 1: every role carries the workload boundary...
deny contains msg if {
	some r in plan.resources("aws_iam_role")
	not plan.is_unknown(r, "permissions_boundary")
	boundary := plan.get(r, "permissions_boundary", "")
	not regex.match(boundary_pattern, boundary)
	msg := sprintf("%s: IAM roles must carry the workload permissions boundary (got %q)", [r.address, boundary])
}

# ...and lives under the workload path, the only path the CI deploy role may create roles in.
deny contains msg if {
	some r in plan.resources("aws_iam_role")
	path := plan.get(r, "path", "/")
	not regex.match(workload_path_pattern, path)
	msg := sprintf("%s: IAM roles must use the /<project>/workload/ path (got %q)", [r.address, path])
}

# Allow statements from every inline and managed policy in the plan.
allow_statements contains entry if {
	some r in plan.resources_after
	r.type in policy_types
	is_string(r.after.policy)
	doc := json.unmarshal(r.after.policy)
	some statement in plan.as_array(doc.Statement)
	object.get(statement, "Effect", "Allow") == "Allow"
	entry := {"address": r.address, "statement": statement}
}

# Rule 2: no statement allows every action on every resource.
deny contains msg if {
	some entry in allow_statements
	some action in plan.as_array(object.get(entry.statement, "Action", []))
	action in {"*", "*:*"}
	some resource in plan.as_array(object.get(entry.statement, "Resource", []))
	resource == "*"
	msg := sprintf("%s: statement %q allows every action on every resource", [entry.address, object.get(entry.statement, "Sid", "(no Sid)")])
}

# Workloads never manage IAM; only the bootstrap stack does.
deny contains msg if {
	some entry in allow_statements
	some action in plan.as_array(object.get(entry.statement, "Action", []))
	startswith(lower(action), "iam:")
	msg := sprintf("%s: workload policies must not grant IAM actions (%s)", [entry.address, action])
}

warn contains msg if {
	some r in plan.resources_after
	r.type in policy_types
	plan.is_unknown(r, "policy")
	msg := sprintf("%s: policy document isn't known until apply, so it can't be checked here", [r.address])
}
