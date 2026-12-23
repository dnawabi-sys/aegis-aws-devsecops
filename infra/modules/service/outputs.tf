output "function_name" {
  description = "Name of the Lambda function."
  value       = aws_lambda_function.api.function_name
}

output "function_arn" {
  description = "ARN of the Lambda function."
  value       = aws_lambda_function.api.arn
}

output "invoke_arn" {
  description = "ARN API Gateway uses to invoke the function."
  value       = aws_lambda_function.api.invoke_arn
}

output "role_arn" {
  description = "ARN of the execution role."
  value       = aws_iam_role.lambda.arn
}

output "log_group_name" {
  description = "Function log group."
  value       = aws_cloudwatch_log_group.lambda.name
}

output "timeout_seconds" {
  description = "Function timeout (used by the duration alarm)."
  value       = aws_lambda_function.api.timeout
}
