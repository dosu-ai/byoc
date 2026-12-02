output "bootstrap" {
  description = "adx-aws-bootstrap's outputs, for Dosu: send them as adx-bootstrap.json (eks-preflight.sh after writes it). No secret values."
  value       = module.aws
}
