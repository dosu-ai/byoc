# Times relative to now for the support window's tests: a run block's
# variables can't call functions, but can read another run's outputs.

output "in_24h" {
  value = timeadd(plantimestamp(), "24h")
}

output "in_72h" {
  value = timeadd(plantimestamp(), "72h")
}

output "in_200h" {
  value = timeadd(plantimestamp(), "200h")
}
