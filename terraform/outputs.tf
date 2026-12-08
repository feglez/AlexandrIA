output "workspace" {
  description = "Terraform workspace, which is the environment: prod or lab."
  value       = terraform.workspace
}
