output "deployment_name" {
  description = "Name of the Kubernetes deployment"
  value       = kubernetes_deployment_v1.this.metadata[0].name
}

output "service_name" {
  description = "Name of the Kubernetes service"
  value       = kubernetes_service_v1.this.metadata[0].name
}

output "service_account_name" {
  description = "Name of the ServiceAccount used by the pod"
  value       = kubernetes_service_account_v1.this.metadata[0].name
}

output "service_port" {
  description = "Port of the Kubernetes service"
  value       = var.service_port
}

output "rsyslog_service_name" {
  description = "Name of the rsyslog Kubernetes service"
  value       = module.rsyslog.service_name
}

output "rsyslog_service_fqdn" {
  description = "In-cluster FQDN of the rsyslog service"
  value       = module.rsyslog.service_fqdn
}

output "rsyslog_service_port" {
  description = "Port of the rsyslog Kubernetes service"
  value       = module.rsyslog.service_port
}
