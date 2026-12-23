package terraform.dynamodb_test

import data.lib.testing
import data.terraform.dynamodb
import rego.v1

key := "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"

good_table := {
	"server_side_encryption": [{"enabled": true, "kms_key_arn": key}],
	"point_in_time_recovery": [{"enabled": true}],
}

table_plan(after) := testing.plan([testing.change("aws_dynamodb_table", "tasks", after)])

test_encrypted_recoverable_table_passes if {
	count(dynamodb.deny) == 0 with input as table_plan(good_table)
}

test_aws_owned_key_is_denied if {
	denies := dynamodb.deny with input as table_plan(object.union(good_table, {"server_side_encryption": []}))
	some msg in denies
	contains(msg, "customer-managed KMS key")
}

test_encryption_without_a_cmk_is_denied if {
	denies := dynamodb.deny with input as table_plan(object.union(good_table, {"server_side_encryption": [{"enabled": true, "kms_key_arn": ""}]}))
	count(denies) == 1
}

test_key_known_only_at_apply_passes if {
	plan := testing.plan([testing.change_with_unknown(
		"aws_dynamodb_table", "tasks",
		object.union(good_table, {"server_side_encryption": [{"enabled": true, "kms_key_arn": null}]}),
		{"server_side_encryption": [{"kms_key_arn": true}]},
	)])
	count(dynamodb.deny) == 0 with input as plan
}

test_missing_point_in_time_recovery_is_denied if {
	denies := dynamodb.deny with input as table_plan(object.union(good_table, {"point_in_time_recovery": [{"enabled": false}]}))
	some msg in denies
	contains(msg, "point-in-time recovery")
}
