output "api_url" {
  description = "Base URL of the API stage, e.g. https://<id>.execute-api.us-east-1.amazonaws.com/v1"
  value       = aws_api_gateway_stage.this.invoke_url
}

output "rest_api_name" {
  description = "Name of the REST API (the ApiName metric dimension)."
  value       = aws_api_gateway_rest_api.this.name
}

output "stage_name" {
  description = "Name of the stage."
  value       = aws_api_gateway_stage.this.stage_name
}

output "user_pool_id" {
  description = "Cognito user pool ID (for creating users and signing in)."
  value       = aws_cognito_user_pool.this.id
}

output "user_pool_client_id" {
  description = "Cognito app client ID (for signing in)."
  value       = aws_cognito_user_pool_client.api.id
}

output "web_acl_name" {
  description = "Name of the WAF web ACL, or null when WAF is off."
  value       = var.enable_waf ? aws_wafv2_web_acl.this[0].name : null
}
