output "bootstrap" {
  description = "dosu-aws-bootstrap's outputs, for Dosu: send them as dosu-bootstrap.json (eks-preflight.sh after writes it). No secret values."
  value       = module.aws
}
