package terraform.logs_test

import data.lib.testing
import data.terraform.logs
import rego.v1

good_group := {
	"name": "/aws/lambda/aegis-dev-api",
	"kms_key_id": "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555",
	"retention_in_days": 365,
}

group_plan(after) := testing.plan([testing.change("aws_cloudwatch_log_group", "lambda", after)])

test_encrypted_group_with_retention_passes if {
	count(logs.deny) == 0 with input as group_plan(good_group)
}

test_unencrypted_group_is_denied if {
	denies := logs.deny with input as group_plan(object.union(good_group, {"kms_key_id": null}))
	some msg in denies
	contains(msg, "KMS")
}

test_keep_forever_is_denied if {
	denies := logs.deny with input as group_plan(object.union(good_group, {"retention_in_days": 0}))
	some msg in denies
	contains(msg, "retention")
}
