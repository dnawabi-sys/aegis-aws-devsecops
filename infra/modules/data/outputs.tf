output "table_name" {
  description = "Name of the tasks table."
  value       = aws_dynamodb_table.tasks.name
}

output "table_arn" {
  description = "ARN of the tasks table."
  value       = aws_dynamodb_table.tasks.arn
}
