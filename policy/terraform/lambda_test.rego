package terraform.lambda_test

import data.lib.testing
import data.terraform.lambda
import rego.v1

digest_uri := "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

good_function := {
	"package_type": "Image",
	"image_uri": digest_uri,
	"kms_key_arn": "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555",
	"tracing_config": [{"mode": "Active"}],
	"vpc_config": [{"subnet_ids": ["subnet-a", "subnet-b"], "security_group_ids": ["sg-a"]}],
}

function_plan(after) := testing.plan([testing.change("aws_lambda_function", "api", after)])

test_hardened_function_passes if {
	count(lambda.deny) == 0 with input as function_plan(good_function)
}

test_function_outside_vpc_is_denied if {
	denies := lambda.deny with input as function_plan(object.union(good_function, {"vpc_config": []}))
	some msg in denies
	contains(msg, "inside the VPC")
}

test_function_without_tracing_is_denied if {
	denies := lambda.deny with input as function_plan(object.union(good_function, {"tracing_config": [{"mode": "PassThrough"}]}))
	some msg in denies
	contains(msg, "X-Ray")
}

test_unencrypted_env_vars_are_denied if {
	denies := lambda.deny with input as function_plan(object.union(good_function, {"kms_key_arn": null}))
	some msg in denies
	contains(msg, "environment variables")
}

test_image_tag_is_denied if {
	denies := lambda.deny with input as function_plan(object.union(good_function, {"image_uri": "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api:latest"}))
	some msg in denies
	contains(msg, "pinned by digest")
}
