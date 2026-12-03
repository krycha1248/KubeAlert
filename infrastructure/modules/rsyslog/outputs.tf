output "namespace" {
  description = "Kubernetes namespace where rsyslog is deployed"
  value       = local.namespace
}

output "deployment_name" {
  description = "Name of the rsyslog Kubernetes deployment"
  value       = kubernetes_deployment_v1.this.metadata[0].name
}

output "service_name" {
  description = "Name of the rsyslog Kubernetes service"
  value       = kubernetes_service_v1.this.metadata[0].name
}

output "service_fqdn" {
  description = "In-cluster FQDN of the rsyslog service (use this as SYSLOG_HOST in KubeAlert)"
  value       = "${kubernetes_service_v1.this.metadata[0].name}.${local.namespace}.svc.cluster.local"
}

output "service_port" {
  description = "Port exposed by the rsyslog Kubernetes service"
  value       = var.service_port
}

output "config_map_name" {
  description = "Name of the ConfigMap holding rsyslog.conf"
  value       = kubernetes_config_map_v1.this.metadata[0].name
}

output "pvc_name" {
  description = "Name of the PersistentVolumeClaim for log storage (null if persistence is disabled)"
  value       = var.persistence_enabled ? kubernetes_persistent_volume_claim_v1.this[0].metadata[0].name : null
}
