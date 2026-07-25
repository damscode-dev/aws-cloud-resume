terraform {
  backend "s3" {
    bucket         = "damscode-terraform-state-2026"  # The one you just created
    key            = "terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-locking"
  }
}
resource "aws_dynamodb_table" "resume_counter" {
  name         = "cloud-resume-stats"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "ID"

  attribute {
    name = "ID"
    type = "S"
  }
  tags = {
    Project   = "cloud-resume-challenge"
    Deployed  = "github-actions"
  }
}
# 1. Create a Zip file of your code (Terraform does this automatically)

# 2. Create the IAM Role for the Lambda
resource "aws_iam_role" "iam_for_lambda" {
  name = "iam_for_lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

# 3. Give the Lambda permission to write to DynamoDB (Least Privilege)
resource "aws_iam_role_policy" "dynamodb_lambda_policy" {
  name = "dynamodb_lambda_policy"
  role = aws_iam_role.iam_for_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["dynamodb:UpdateItem", "dynamodb:GetItem"]
      Resource = aws_dynamodb_table.resume_counter.arn
    }]
  })
}

# 4. Create the Lambda Function
resource "aws_lambda_function" "visitor_counter_lambda" {
  filename      = data.archive_file.lambda_zip.output_path
  function_name = "visitor_counter"
  role          = aws_iam_role.iam_for_lambda.arn
  handler       = "lambda_function.lambda_handler"
  runtime       = "python3.12"

  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
}
# 5. Create the API Gateway (The Front Door)
resource "aws_apigatewayv2_api" "lambda_api" {
  name          = "visitor_api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = ["http://damscode-cloud-resume-2026.s3-website-us-east-1.amazonaws.com"]
    allow_methods = ["GET"]
    allow_headers = ["content-type"]
    max_age       = 300
  }
}
# 6. Give API Gateway permission to invoke your Lambda
resource "aws_lambda_permission" "api_gw" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.visitor_counter_lambda.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.lambda_api.execution_arn}/*/*"
}

# 7. Print the final URL to the terminal
output "api_url" {
  value = aws_apigatewayv2_api.lambda_api.api_endpoint
}
# 8. Create the S3 Bucket for the Frontend

resource "aws_s3_bucket" "resume_bucket" {

  bucket = "damscode-cloud-resume-2026" 

}



# 9. Enable Static Website Hosting

resource "aws_s3_bucket_website_configuration" "resume_site" {

  bucket = aws_s3_bucket.resume_bucket.id



  index_document {

    suffix = "index.html"

  }

}



# 10. Open the bucket to the public so people can see your resume

resource "aws_s3_bucket_public_access_block" "resume_public" {

  bucket = aws_s3_bucket.resume_bucket.id



  block_public_acls       = false

  block_public_policy     = false

  ignore_public_acls      = false

  restrict_public_buckets = false

}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/lambda_function.py"
  output_path = "${path.module}/lambda_function_payload.zip"
}

resource "aws_s3_object" "index_html" {
  bucket       = "damscode-cloud-resume-2026"
  key          = "index.html"
  source       = "${path.module}/index.html"
  content_type = "text/html"
  etag         = filemd5("${path.module}/index.html")
}



resource "aws_cloudwatch_log_group" "api_gw_logs" {
  name              = "/aws/api-gw/visitor_api"
  retention_in_days = 7
}


resource "aws_apigatewayv2_integration" "lambda_integration" {
  api_id           = aws_apigatewayv2_api.lambda_api.id
  integration_type = "AWS_PROXY"
  integration_uri  = aws_lambda_function.visitor_counter_lambda.arn
}


resource "aws_apigatewayv2_route" "lambda_route" {
  api_id    = aws_apigatewayv2_api.lambda_api.id
  route_key = "GET /"
  target    = "integrations/${aws_apigatewayv2_integration.lambda_integration.id}"
}


# SNS Topic and CloudWatch Config for Alerts and Email Notifs

resource "aws_apigatewayv2_stage" "api_stage" {
  api_id      = aws_apigatewayv2_api.lambda_api.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gw_logs.arn
    format          = jsonencode({
      requestId   = "$context.requestId"
      ip          = "$context.identity.sourceIp"
      status      = "$context.status"
      latency     = "$context.responseLatency"
      error       = "$context.integrationErrorMessage"
    })
  }
}


resource "aws_sns_topic" "api_alerts" {
  name = "api-gateway-errors-topic"
}

resource "aws_sns_topic_subscription" "email_sub" {
  topic_arn = aws_sns_topic.api_alerts.arn
  protocol  = "email"
  endpoint  = "damscode@gmail.com"
}



resource "aws_cloudwatch_metric_alarm" "api_5xx_alarm" {
  alarm_name          = "api-gateway-5xx-errors"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = "1"
  metric_name         = "5XXError"
  namespace           = "AWS/ApiGateway"
  period              = "60" # Check every 60 seconds
  statistic           = "Sum"
  threshold           = "1"
  alarm_description   = "Triggers when the API Gateway returns a 5XX server error"

  dimensions = {
    ApiId = aws_apigatewayv2_api.lambda_api.id
    Stage = aws_apigatewayv2_stage.api_stage.name
  }

  alarm_actions = [aws_sns_topic.api_alerts.arn]
}


# Visual Dashboard for Proper Monitoring

resource "aws_cloudwatch_dashboard" "api_dashboard" {
  dashboard_name = "API-Gateway-Performance"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          metrics = [
            [ "AWS/ApiGatewayV2", "Count", "ApiId", aws_apigatewayv2_api.lambda_api.id ]
          ]
          period = 60
          stat   = "Sum"
          title  = "API Traffic (Request Count)"
          region = "us-east-1"
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          metrics = [
            [ "AWS/ApiGatewayV2", "Latency", "ApiId", aws_apigatewayv2_api.lambda_api.id ]
          ]
          period = 60
          stat   = "Average"
          title  = "API Latency (Average ms)"
          region = "us-east-1"
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 24
        height = 6
        properties = {
          metrics = [
            [ "AWS/ApiGatewayV2", "5XXError", "ApiId", aws_apigatewayv2_api.lambda_api.id, { "label": "Server Errors (5XX)" } ],
            [ "AWS/ApiGatewayV2", "4XXError", "ApiId", aws_apigatewayv2_api.lambda_api.id, { "label": "Client Errors (4XX)" } ]
          ]
          period = 60
          stat   = "Sum"
          title  = "API Errors"
          region = "us-east-1"
          view   = "timeSeries"
          annotations = {
            horizontal = [
              {
                value = 2
                label = "Alarm Threshold ( > 2 Errors )"
                color = "#d13212"
              }
            ]
          }
        }
      }
    ]
  })
}

# 1. CloudFront Origin Access Control (OAC)
resource "aws_cloudfront_origin_access_control" "resume_oac" {
  name                              = "resume-s3-oac"
  description                       = "OAC for Cloud Resume S3 Bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# 2. CloudFront CDN Distribution
resource "aws_cloudfront_distribution" "s3_distribution" {
  origin {
    # MUST use the REST API domain name for SigV4/OAC authentication
    domain_name              = aws_s3_bucket.resume_bucket.bucket_regional_domain_name
    origin_id                = "S3-Resume-Origin"
    origin_access_control_id = aws_cloudfront_origin_access_control.resume_oac.id
  }

  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "S3-Resume-Origin"

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 3600
    max_ttl                = 86400
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# 1. Generate the IAM Policy Document
data "aws_iam_policy_document" "allow_access_from_cloudfront" {
  statement {
    sid    = "AllowCloudFrontServicePrincipalReadOnly"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.resume_bucket.arn}/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudfront_distribution.s3_distribution.arn]
    }
  }
}

# 2. Attach Policy to S3 Bucket
resource "aws_s3_bucket_policy" "allow_access_from_cloudfront" {
  bucket = aws_s3_bucket.resume_bucket.id
  policy = data.aws_iam_policy_document.allow_access_from_cloudfront.json
}
