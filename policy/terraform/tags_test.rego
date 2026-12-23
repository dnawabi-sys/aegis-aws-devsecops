package terraform.tags_test

import data.lib.testing
import data.terraform.tags
import rego.v1

test_resource_with_required_tags_passes if {
	plan := testing.plan([testing.change("aws_sns_topic", "alerts", {"tags_all": testing.default_tags})])
	count(tags.deny) == 0 with input as plan
}

test_missing_tag_is_denied if {
	plan := testing.plan([testing.change("aws_sns_topic", "alerts", {"tags_all": {"Project": "aegis"}})])
	denies := tags.deny with input as plan
	some msg in denies
	contains(msg, "Environment")
	contains(msg, "ManagedBy")
}

test_untaggable_resource_is_ignored if {
	plan := testing.plan([testing.change("aws_iam_role_policy", "lambda", {"policy": "{}"})])
	count(tags.deny) == 0 with input as plan
}

test_tags_known_only_at_apply_are_ignored if {
	plan := testing.plan([testing.change_with_unknown("aws_sns_topic", "alerts", {"tags_all": null}, {"tags_all": true})])
	count(tags.deny) == 0 with input as plan
}
