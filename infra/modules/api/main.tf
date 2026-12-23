# REST API (not an HTTP API) because WAF can only attach to REST APIs.
resource "aws_api_gateway_rest_api" "this" {
  name        = "${var.name}-api"
  description = "Aegis tasks API"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  # If the API ever has to be replaced, stand up the new one before removing the old one.
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_authorizer" "cognito" {
  name            = "${var.name}-cognito"
  rest_api_id     = aws_api_gateway_rest_api.this.id
  type            = "COGNITO_USER_POOLS"
  provider_arns   = [aws_cognito_user_pool.this.arn]
  identity_source = "method.request.header.Authorization"
}

resource "aws_api_gateway_request_validator" "params" {
  name                        = "${var.name}-validate-params"
  rest_api_id                 = aws_api_gateway_rest_api.this.id
  validate_request_parameters = true
  validate_request_body       = false # bodies are validated strictly by the app (Pydantic)
}

# ---------------- Resources (paths) ----------------

resource "aws_api_gateway_resource" "health" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "health"
}

resource "aws_api_gateway_resource" "tasks" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "tasks"
}

resource "aws_api_gateway_resource" "task" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_resource.tasks.id
  path_part   = "{task_id}"
}

# ---------------- Methods ----------------
# Only these exact routes reach Lambda; any other method or path is rejected by the gateway.

resource "aws_api_gateway_method" "health" {
  #checkov:skip=CKV_AWS_59:Public health check for uptime probes and the CI smoke test; returns only status and version.
  rest_api_id          = aws_api_gateway_rest_api.this.id
  resource_id          = aws_api_gateway_resource.health.id
  http_method          = "GET"
  authorization        = "NONE"
  request_validator_id = aws_api_gateway_request_validator.params.id
}

locals {
  task_routes = {
    "GET /tasks"              = { resource_id = aws_api_gateway_resource.tasks.id, method = "GET", has_task_id = false }
    "POST /tasks"             = { resource_id = aws_api_gateway_resource.tasks.id, method = "POST", has_task_id = false }
    "GET /tasks/{task_id}"    = { resource_id = aws_api_gateway_resource.task.id, method = "GET", has_task_id = true }
    "PATCH /tasks/{task_id}"  = { resource_id = aws_api_gateway_resource.task.id, method = "PATCH", has_task_id = true }
    "DELETE /tasks/{task_id}" = { resource_id = aws_api_gateway_resource.task.id, method = "DELETE", has_task_id = true }
  }
}

# Authorization is hardcoded, not a variable: no task route can be made public by accident.
resource "aws_api_gateway_method" "tasks" {
  for_each = local.task_routes

  rest_api_id          = aws_api_gateway_rest_api.this.id
  resource_id          = each.value.resource_id
  http_method          = each.value.method
  authorization        = "COGNITO_USER_POOLS"
  authorizer_id        = aws_api_gateway_authorizer.cognito.id
  request_validator_id = aws_api_gateway_request_validator.params.id
  request_parameters   = each.value.has_task_id ? { "method.request.path.task_id" = true } : {}
}

# ---------------- Lambda proxy integrations ----------------

resource "aws_api_gateway_integration" "health" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.health.id
  http_method             = aws_api_gateway_method.health.http_method
  type                    = "AWS_PROXY"
  integration_http_method = "POST"
  uri                     = var.lambda_invoke_arn
}

resource "aws_api_gateway_integration" "tasks" {
  for_each = aws_api_gateway_method.tasks

  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = each.value.resource_id
  http_method             = each.value.http_method
  type                    = "AWS_PROXY"
  integration_http_method = "POST"
  uri                     = var.lambda_invoke_arn
}

resource "aws_lambda_permission" "apigateway" {
  statement_id  = "AllowInvokeFromApiStage"
  action        = "lambda:InvokeFunction"
  function_name = var.lambda_function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.this.execution_arn}/${var.stage_name}/*/*"
}

# ---------------- Gateway error responses ----------------
# Errors API Gateway returns itself (401 from the authorizer, 403, 429 throttling, 5xx)
# never reach the app, so they get the same security headers here.

resource "aws_api_gateway_gateway_response" "defaults" {
  for_each = toset(["DEFAULT_4XX", "DEFAULT_5XX"])

  rest_api_id   = aws_api_gateway_rest_api.this.id
  response_type = each.key

  response_parameters = {
    "gatewayresponse.header.Strict-Transport-Security"    = "'max-age=63072000; includeSubDomains'"
    "gatewayresponse.header.X-Content-Type-Options"       = "'nosniff'"
    "gatewayresponse.header.X-Frame-Options"              = "'DENY'"
    "gatewayresponse.header.Referrer-Policy"              = "'no-referrer'"
    "gatewayresponse.header.Cross-Origin-Resource-Policy" = "'same-origin'"
    "gatewayresponse.header.Cache-Control"                = "'no-store'"
  }

  response_templates = {
    "application/json" = "{\"detail\":$context.error.messageString}"
  }
}

# ---------------- Deployment and stage ----------------

resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  # Redeploy whenever any route, integration or gateway response changes.
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.health,
      aws_api_gateway_resource.tasks,
      aws_api_gateway_resource.task,
      aws_api_gateway_method.health,
      aws_api_gateway_method.tasks,
      aws_api_gateway_integration.health,
      aws_api_gateway_integration.tasks,
      aws_api_gateway_gateway_response.defaults,
      aws_api_gateway_authorizer.cognito,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.health, aws_api_gateway_integration.tasks]
}

resource "aws_cloudwatch_log_group" "access" {
  name              = "/aws/apigateway/${var.name}-api/access"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
}

# API Gateway would create this group on first use, unencrypted and kept forever.
# Creating it first sets the key and retention.
resource "aws_cloudwatch_log_group" "execution" {
  name              = "API-Gateway-Execution-Logs_${aws_api_gateway_rest_api.this.id}/${var.stage_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
}

resource "aws_api_gateway_stage" "this" {
  #checkov:skip=CKV_AWS_120:Caching costs ~$14/month minimum, and responses are per-user, so they must never be shared from a cache.
  #checkov:skip=CKV2_AWS_51:Client certificates authenticate API Gateway to HTTP backends; this uses a Lambda proxy integration.
  #checkov:skip=CKV2_AWS_77:WAF (with the Log4j managed rules) is optional and off by default for cost; see waf.tf.
  #checkov:skip=CKV2_AWS_29:WAF is optional (enable_waf, ~$8-10/month) and off by default for cost; when on, it attaches to this stage.
  rest_api_id          = aws_api_gateway_rest_api.this.id
  deployment_id        = aws_api_gateway_deployment.this.id
  stage_name           = var.stage_name
  xray_tracing_enabled = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.access.arn
    format = jsonencode({
      requestId          = "$context.requestId"
      extendedRequestId  = "$context.extendedRequestId"
      sourceIp           = "$context.identity.sourceIp"
      userAgent          = "$context.identity.userAgent"
      requestTime        = "$context.requestTime"
      httpMethod         = "$context.httpMethod"
      resourcePath       = "$context.resourcePath"
      status             = "$context.status"
      protocol           = "$context.protocol"
      responseLength     = "$context.responseLength"
      responseLatency    = "$context.responseLatency"
      integrationLatency = "$context.integrationLatency"
      userSub            = "$context.authorizer.claims.sub"
      authorizerError    = "$context.authorizer.error"
      errorMessage       = "$context.error.message"
      wafStatus          = "$context.waf.status"
    })
  }

  depends_on = [aws_cloudwatch_log_group.execution]
}

resource "aws_api_gateway_method_settings" "all" {
  #checkov:skip=CKV_AWS_225:Caching is off on purpose (cost, and responses are per-user).
  #checkov:skip=CKV_AWS_308:No cache exists, so there is no cache data to encrypt.
  rest_api_id = aws_api_gateway_rest_api.this.id
  stage_name  = aws_api_gateway_stage.this.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    logging_level          = "ERROR"
    data_trace_enabled     = false # full request/response logging would capture tokens and user data
    throttling_rate_limit  = var.throttle_rate_limit
    throttling_burst_limit = var.throttle_burst_limit
    caching_enabled        = false
  }
}
