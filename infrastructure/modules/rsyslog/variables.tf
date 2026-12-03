variable "namespace" {
  description = "Kubernetes namespace to deploy rsyslog into"
  type        = string
  default     = "rsyslog"
}

variable "create_namespace" {
  description = "Whether to create the Kubernetes namespace"
  type        = bool
  default     = true
}

variable "app_name" {
  description = "Name of the rsyslog deployment and Kubernetes resources prefix"
  type        = string
  default     = "rsyslog"
}

variable "image_name" {
  description = "Docker image repository name for rsyslog"
  type        = string
  default     = "rsyslog/rsyslog"
}

variable "image_tag" {
  description = "Docker image tag to deploy"
  type        = string
  default     = "latest"
}

variable "fs_group" {
  description = "GID applied by Kubernetes securityContext.fsGroup for writable PVC access"
  type        = number
  default     = 2000
}

variable "image_pull_policy" {
  description = "Kubernetes image pull policy"
  type        = string
  default     = "IfNotPresent"
}

variable "image_pull_secrets" {
  description = "List of names of Kubernetes image pull secrets for private registry access"
  type        = list(string)
  default     = []
}

variable "replicas" {
  description = "Number of deployment replicas"
  type        = number
  default     = 1
}

variable "container_port" {
  description = "Port on which rsyslog listens inside the container"
  type        = number
  default     = 514
}

variable "service_port" {
  description = "Port exposed by the Kubernetes ClusterIP service"
  type        = number
  default     = 514
}

variable "enable_udp" {
  description = "Whether to enable syslog reception over UDP (imudp)"
  type        = bool
  default     = true
}

variable "enable_tcp" {
  description = "Whether to enable syslog reception over TCP (imtcp)"
  type        = bool
  default     = true
}

variable "log_to_stdout" {
  description = "Whether to also write received logs to container stdout (visible in kubectl logs)"
  type        = bool
  default     = true
}

variable "custom_rsyslog_conf" {
  description = "Optional custom rsyslog.conf content overriding the default configuration"
  type        = string
  default     = ""
}

variable "log_storage_path" {
  description = "Directory inside the container where received logs are written"
  type        = string
  default     = "/var/log/rsyslog"
}

variable "persistence_enabled" {
  description = "Whether to persist logs using a PersistentVolumeClaim"
  type        = bool
  default     = true
}

variable "storage_class_name" {
  description = "StorageClass name for the PersistentVolumeClaim (null uses cluster default)"
  type        = string
  default     = null
}

variable "storage_size" {
  description = "Size of the PersistentVolumeClaim for log storage"
  type        = string
  default     = "5Gi"
}

variable "resources" {
  description = "Resource limits and requests for the rsyslog container"
  type = object({
    limits = object({
      cpu    = string
      memory = string
    })
    requests = object({
      cpu    = string
      memory = string
    })
  })
  default = {
    limits = {
      cpu    = "200m"
      memory = "256Mi"
    }
    requests = {
      cpu    = "50m"
      memory = "64Mi"
    }
  }
}

variable "extra_labels" {
  description = "Extra labels to attach to all resources"
  type        = map(string)
  default     = {}
}
