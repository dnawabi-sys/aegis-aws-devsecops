package terraform.iam_test

import data.lib.testing
import data.terraform.iam
import rego.v1

boundary := "arn:aws:iam::123456789012:policy/aegis-workload-boundary"

good_role := {"permissions_boundary": boundary, "path": "/aegis/workload/", "tags_all": testing.default_tags}

role_plan(after) := testing.plan([testing.change("aws_iam_role", "lambda", after)])

policy_plan(statements) := testing.plan([testing.change(
	"aws_iam_role_policy", "lambda",
	{"policy": json.marshal({"Version": "2012-10-17", "Statement": statements})},
)])

test_role_with_boundary_and_workload_path_passes if {
	count(iam.deny) == 0 with input as role_plan(good_role)
}

test_role_without_boundary_is_denied if {
	denies := iam.deny with input as role_plan(object.union(good_role, {"permissions_boundary": null}))
	some msg in denies
	contains(msg, "permissions boundary")
}

test_role_with_some_other_boundary_is_denied if {
	denies := iam.deny with input as role_plan(object.union(good_role, {"permissions_boundary": "arn:aws:iam::123456789012:policy/AdministratorAccess"}))
	count(denies) == 1
}

test_role_outside_workload_path_is_denied if {
	denies := iam.deny with input as role_plan(object.union(good_role, {"path": "/"}))
	some msg in denies
	contains(msg, "workload/ path")
}

test_unknown_boundary_is_not_a_failure if {
	plan := testing.plan([testing.change_with_unknown(
		"aws_iam_role", "lambda",
		object.union(good_role, {"permissions_boundary": null}),
		{"permissions_boundary": true},
	)])
	count(iam.deny) == 0 with input as plan
}

test_scoped_policy_passes if {
	count(iam.deny) == 0 with input as policy_plan([{
		"Sid": "Table", "Effect": "Allow",
		"Action": ["dynamodb:GetItem", "dynamodb:PutItem"],
		"Resource": "arn:aws:dynamodb:us-east-1:123456789012:table/aegis-dev-tasks",
	}])
}

test_star_on_star_is_denied if {
	denies := iam.deny with input as policy_plan([{"Sid": "Everything", "Effect": "Allow", "Action": "*", "Resource": "*"}])
	some msg in denies
	contains(msg, "every action on every resource")
}

test_star_on_star_inside_a_list_is_denied if {
	denies := iam.deny with input as policy_plan([{"Effect": "Allow", "Action": ["s3:GetObject", "*"], "Resource": ["arn:aws:s3:::x", "*"]}])
	count(denies) == 1
}

test_star_in_a_deny_statement_is_fine if {
	count(iam.deny) == 0 with input as policy_plan([{"Effect": "Deny", "Action": "*", "Resource": "*"}])
}

test_workload_granting_iam_is_denied if {
	denies := iam.deny with input as policy_plan([{"Effect": "Allow", "Action": "iam:PassRole", "Resource": "arn:aws:iam::123456789012:role/x"}])
	some msg in denies
	contains(msg, "must not grant IAM actions")
}

test_unknown_policy_only_warns if {
	plan := testing.plan([testing.change_with_unknown("aws_iam_role_policy", "lambda", {"policy": null}, {"policy": true})])
	count(iam.deny) == 0 with input as plan
	count(iam.warn) == 1 with input as plan
}
