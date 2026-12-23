output "api_url" {
  description = "Base URL of the API, e.g. <api_url>/health"
  value       = module.api.api_url
}

output "user_pool_id" {
  description = "Cognito user pool ID (create users with `aws cognito-idp admin-create-user`)."
  value       = module.api.user_pool_id
}

output "user_pool_client_id" {
  description = "Cognito app client ID (used by scripts/get-token.sh)."
  value       = module.api.user_pool_client_id
}

output "function_name" {
  description = "Name of the Lambda function."
  value       = module.service.function_name
}

output "table_name" {
  description = "Name of the DynamoDB table."
  value       = module.data.table_name
}

output "alerts_topic_arn" {
  description = "SNS topic that receives every alarm."
  value       = module.observability.alerts_topic_arn
}

output "dashboard_name" {
  description = "CloudWatch dashboard for this environment."
  value       = module.observability.dashboard_name
}
