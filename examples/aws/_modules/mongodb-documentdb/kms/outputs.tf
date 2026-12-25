output "key_arn" {
  description = "ARN of the CMK."
  value       = aws_kms_key.this[0].arn
}
