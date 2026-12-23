# Rule 5: every CloudWatch log group is KMS-encrypted and expires.
package terraform.logs

import data.lib.plan
import rego.v1

deny contains msg if {
	some r in plan.resources("aws_cloudwatch_log_group")
	not plan.is_unknown(r, "kms_key_id")
	plan.get(r, "kms_key_id", "") == ""
	msg := sprintf("%s: log groups must be encrypted with a customer-managed KMS key", [r.address])
}

# 0 (or unset) means "keep forever": unbounded cost, and logs kept past their use.
deny contains msg if {
	some r in plan.resources("aws_cloudwatch_log_group")
	plan.get(r, "retention_in_days", 0) == 0
	msg := sprintf("%s: log groups must set a retention period", [r.address])
}
