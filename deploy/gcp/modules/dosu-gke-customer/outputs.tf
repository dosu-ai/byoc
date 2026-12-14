output "bootstrap" {
  description = "dosu-gcp-bootstrap's outputs, for Dosu: send them as dosu-bootstrap.json (gke-preflight.sh after writes it). Emails and names, no secret values."
  value       = module.gcp
}

output "image_repository" {
  description = "The only repository the installation's pods may run images from."
  value       = local.image_repository
}
