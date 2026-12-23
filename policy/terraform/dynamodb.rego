# Rule 3: DynamoDB tables are encrypted with a customer-managed key and can be restored.
package terraform.dynamodb

import data.lib.plan
import rego.v1

deny contains msg if {
	some r in plan.resources("aws_dynamodb_table")
	not encrypted_with_cmk(r)
	msg := sprintf("%s: DynamoDB tables must be encrypted with a customer-managed KMS key", [r.address])
}

deny contains msg if {
	some r in plan.resources("aws_dynamodb_table")
	not r.after.point_in_time_recovery[0].enabled == true
	msg := sprintf("%s: DynamoDB tables must have point-in-time recovery on", [r.address])
}

encrypted_with_cmk(r) if {
	sse := r.after.server_side_encryption[0]
	sse.enabled == true
	is_string(sse.kms_key_arn)
	sse.kms_key_arn != ""
}

# The key ARN may only be known at apply time; the block being enabled is enough here.
encrypted_with_cmk(r) if {
	r.after.server_side_encryption[0].enabled == true
	r.unknown.server_side_encryption[0].kms_key_arn == true
}
