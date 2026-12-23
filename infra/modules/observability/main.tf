data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# ---------------- Alert topic ----------------

resource "aws_sns_topic" "alerts" {
  name              = "${var.name}-alerts"
  kms_master_key_id = var.kms_key_arn
}

data "aws_iam_policy_document" "alerts" {
  statement {
    sid       = "CloudWatchAlarmsPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid = "AccountManagesTopic"
    actions = [
      "sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe",
      "sns:ListSubscriptionsByTopic", "sns:DeleteTopic", "sns:Publish",
    ]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

# Optional. AWS emails a confirmation link first; alerts only arrive after it's clicked.
resource "aws_sns_topic_subscription" "email" {
  count = var.alert_email == null ? 0 : 1

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---------------- Alarms (CloudWatch free tier: 10) ----------------

locals {
  lambda_dimensions = tomap({ FunctionName = var.lambda_function_name })
  api_dimensions    = tomap({ ApiName = var.rest_api_name, Stage = var.stage_name })

  # Every alarm has the same fields (statistic OR extended set, the other null) so the
  # map has one element type and for_each accepts it.

  alarms = merge(
    {
      lambda-errors = {
        description = "The API function threw an unhandled error."
        namespace   = "AWS/Lambda", metric = "Errors", dimensions = local.lambda_dimensions
        statistic   = "Sum", extended = null, threshold = 1, periods = 1, datapoints = 1
      }
      lambda-throttles = {
        description = "The API function was throttled (concurrency limit reached)."
        namespace   = "AWS/Lambda", metric = "Throttles", dimensions = local.lambda_dimensions
        statistic   = "Sum", extended = null, threshold = 1, periods = 1, datapoints = 1
      }
      lambda-duration-p95 = {
        description = "p95 duration is above 80% of the function timeout; requests are close to timing out."
        namespace   = "AWS/Lambda", metric = "Duration", dimensions = local.lambda_dimensions
        statistic   = null, extended = "p95", threshold = var.lambda_timeout_seconds * 1000 * 0.8, periods = 3, datapoints = 2
      }
      api-5xx = {
        description = "The API returned server errors."
        namespace   = "AWS/ApiGateway", metric = "5XXError", dimensions = local.api_dimensions
        statistic   = "Sum", extended = null, threshold = 1, periods = 1, datapoints = 1
      }
      api-4xx-rate = {
        description = "More than 25% of requests are client errors: possible probing, credential stuffing or a broken client."
        namespace   = "AWS/ApiGateway", metric = "4XXError", dimensions = local.api_dimensions
        statistic   = "Average", extended = null, threshold = 0.25, periods = 3, datapoints = 2
      }
      api-latency-p95 = {
        description = "p95 end-to-end latency is above 2 seconds."
        namespace   = "AWS/ApiGateway", metric = "Latency", dimensions = local.api_dimensions
        statistic   = null, extended = "p95", threshold = 2000, periods = 3, datapoints = 2
      }
    },
    var.web_acl_name == null ? {} : {
      waf-blocked-spike = {
        description = "WAF blocked over 100 requests in 5 minutes: likely an attack or a scanner."
        namespace   = "AWS/WAFV2", metric = "BlockedRequests"
        dimensions  = tomap({ WebACL = var.web_acl_name, Region = data.aws_region.current.region, Rule = "ALL" })
        statistic   = "Sum", extended = null, threshold = 100, periods = 1, datapoints = 1
      }
    },
  )
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.alarms

  alarm_name          = "${var.name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  extended_statistic  = each.value.extended
  period              = 300
  evaluation_periods  = each.value.periods
  datapoints_to_alarm = each.value.datapoints
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching" # no traffic is not an incident

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# ---------------- Dashboard ----------------

locals {
  region = data.aws_region.current.region

  dashboard_widgets = concat(
    [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "API requests and errors", region = local.region, stat = "Sum", period = 300
          metrics = [
            ["AWS/ApiGateway", "Count", "ApiName", var.rest_api_name, "Stage", var.stage_name],
            [".", "4XXError", ".", ".", ".", "."],
            [".", "5XXError", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title = "API latency (p50 / p95)", region = local.region, period = 300
          metrics = [
            ["AWS/ApiGateway", "Latency", "ApiName", var.rest_api_name, "Stage", var.stage_name, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "Lambda invocations, errors, throttles", region = local.region, stat = "Sum", period = 300
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", var.lambda_function_name],
            [".", "Errors", ".", "."],
            [".", "Throttles", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "Lambda duration (p50 / p95)", region = local.region, period = 300
          metrics = [
            ["AWS/Lambda", "Duration", "FunctionName", var.lambda_function_name, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
    ],
    var.web_acl_name == null ? [] : [
      {
        type = "metric", x = 0, y = 12, width = 24, height = 6
        properties = {
          title = "WAF allowed vs blocked", region = local.region, stat = "Sum", period = 300
          metrics = [
            ["AWS/WAFV2", "AllowedRequests", "WebACL", var.web_acl_name, "Region", local.region, "Rule", "ALL"],
            [".", "BlockedRequests", ".", ".", ".", ".", ".", "."],
          ]
        }
      },
    ],
  )
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "${var.name}-overview"
  dashboard_body = jsonencode({ widgets = local.dashboard_widgets })
}
