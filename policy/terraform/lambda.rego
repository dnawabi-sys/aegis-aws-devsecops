# Rule 4: Lambda functions run in a VPC, are traced, encrypt their env vars, and run an
# image pinned by digest.
package terraform.lambda

import data.lib.plan
import rego.v1

deny contains msg if {
	some r in plan.resources("aws_lambda_function")
	count(plan.get(r, "vpc_config", [])) == 0
	msg := sprintf("%s: Lambda functions must run inside the VPC", [r.address])
}

deny contains msg if {
	some r in plan.resources("aws_lambda_function")
	not r.after.tracing_config[0].mode == "Active"
	msg := sprintf("%s: Lambda functions must have active X-Ray tracing", [r.address])
}

deny contains msg if {
	some r in plan.resources("aws_lambda_function")
	not plan.is_unknown(r, "kms_key_arn")
	plan.get(r, "kms_key_arn", "") == ""
	msg := sprintf("%s: Lambda environment variables must be encrypted with a customer-managed KMS key", [r.address])
}

deny contains msg if {
	some r in plan.resources("aws_lambda_function")
	r.after.package_type == "Image"
	not plan.is_unknown(r, "image_uri")
	image := plan.get(r, "image_uri", "")
	not regex.match(`@sha256:[a-f0-9]{64}$`, image)
	msg := sprintf("%s: Lambda images must be pinned by digest, not a tag (got %q)", [r.address, image])
}
