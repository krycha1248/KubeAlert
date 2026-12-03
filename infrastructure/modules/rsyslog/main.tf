locals {
  namespace = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata[0].name : var.namespace

  common_labels = merge(
    {
      "app.kubernetes.io/name"       = var.app_name
      "app.kubernetes.io/instance"   = var.app_name
      "app.kubernetes.io/version"    = var.image_tag
      "app.kubernetes.io/managed-by" = "terraform"
    },
    var.extra_labels
  )

  default_rsyslog_conf = join("\n", compact([
    <<-EOT
      global(
        workDirectory="/var/spool/rsyslog"
        net.enableDNS="off"
      )
    EOT
    ,
    var.enable_udp ? <<-EOT
      module(load="imudp")
      input(type="imudp" port="${var.container_port}")
    EOT
    : "",
    var.enable_tcp ? <<-EOT
      module(load="imtcp")
      input(type="imtcp" port="${var.container_port}")
    EOT
    : "",
    <<-EOT
      template(name="RemoteLogs" type="string" string="${var.log_storage_path}/%HOSTNAME%/%PROGRAMNAME%.log")

      *.* action(type="omfile" dynaFile="RemoteLogs" createDirs="on" dirCreateMode="0755" fileCreateMode="0644")
    EOT
    ,
    var.log_to_stdout ? <<-EOT
      module(load="omstdout")
      *.* action(type="omstdout")
    EOT
    : ""
  ]))

  rsyslog_conf = var.custom_rsyslog_conf != "" ? var.custom_rsyslog_conf : local.default_rsyslog_conf
}

# Optional namespace creation
resource "kubernetes_namespace_v1" "this" {
  count = var.create_namespace ? 1 : 0

  metadata {
    name   = var.namespace
    labels = local.common_labels
  }
}

# Rsyslog configuration
resource "kubernetes_config_map_v1" "this" {
  metadata {
    name      = "${var.app_name}-config"
    namespace = local.namespace
    labels    = local.common_labels
  }

  data = {
    "rsyslog.conf" = local.rsyslog_conf
  }
}

# Optional PersistentVolumeClaim for log storage
resource "kubernetes_persistent_volume_claim_v1" "this" {
  count = var.persistence_enabled ? 1 : 0

  metadata {
    name      = "${var.app_name}-logs"
    namespace = local.namespace
    labels    = local.common_labels
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name

    resources {
      requests = {
        storage = var.storage_size
      }
    }
  }
}

# Rsyslog Deployment
resource "kubernetes_deployment_v1" "this" {
  metadata {
    name      = var.app_name
    namespace = local.namespace
    labels    = local.common_labels
  }

  spec {
    replicas = var.replicas

    strategy {
      type = var.persistence_enabled ? "Recreate" : "RollingUpdate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name" = var.app_name
      }
    }

    template {
      metadata {
        labels = local.common_labels
        annotations = {
          "checksum/config" = sha256(kubernetes_config_map_v1.this.data["rsyslog.conf"])
        }
      }

      spec {
        security_context {
          fs_group = var.fs_group
        }

        dynamic "image_pull_secrets" {
          for_each = var.image_pull_secrets
          content {
            name = image_pull_secrets.value
          }
        }

        container {
          name              = var.app_name
          image             = "${var.image_name}:${var.image_tag}"
          image_pull_policy = var.image_pull_policy
          command           = ["rsyslogd", "-n", "-f", "/etc/rsyslog.conf"]

          dynamic "port" {
            for_each = var.enable_udp ? [1] : []
            content {
              name           = "syslog-udp"
              container_port = var.container_port
              protocol       = "UDP"
            }
          }

          dynamic "port" {
            for_each = var.enable_tcp ? [1] : []
            content {
              name           = "syslog-tcp"
              container_port = var.container_port
              protocol       = "TCP"
            }
          }

          volume_mount {
            name       = "config"
            mount_path = "/etc/rsyslog.conf"
            sub_path   = "rsyslog.conf"
            read_only  = true
          }

          volume_mount {
            name       = "logs"
            mount_path = var.log_storage_path
          }

          volume_mount {
            name       = "spool"
            mount_path = "/var/spool/rsyslog"
          }

          resources {
            limits = {
              cpu    = var.resources.limits.cpu
              memory = var.resources.limits.memory
            }
            requests = {
              cpu    = var.resources.requests.cpu
              memory = var.resources.requests.memory
            }
          }

          dynamic "liveness_probe" {
            for_each = var.enable_tcp ? [1] : []
            content {
              tcp_socket {
                port = var.container_port
              }
              initial_delay_seconds = 5
              period_seconds        = 10
              timeout_seconds       = 3
              failure_threshold     = 3
            }
          }

          dynamic "readiness_probe" {
            for_each = var.enable_tcp ? [1] : []
            content {
              tcp_socket {
                port = var.container_port
              }
              initial_delay_seconds = 3
              period_seconds        = 5
              timeout_seconds       = 2
              failure_threshold     = 2
            }
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.this.metadata[0].name
          }
        }

        volume {
          name = "spool"
          empty_dir {}
        }

        volume {
          name = "logs"

          dynamic "persistent_volume_claim" {
            for_each = var.persistence_enabled ? [1] : []
            content {
              claim_name = kubernetes_persistent_volume_claim_v1.this[0].metadata[0].name
            }
          }

          dynamic "empty_dir" {
            for_each = var.persistence_enabled ? [] : [1]
            content {}
          }
        }
      }
    }
  }
}

# ClusterIP Service
resource "kubernetes_service_v1" "this" {
  metadata {
    name      = var.app_name
    namespace = local.namespace
    labels    = local.common_labels
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name" = var.app_name
    }

    dynamic "port" {
      for_each = var.enable_udp ? [1] : []
      content {
        name        = "syslog-udp"
        port        = var.service_port
        target_port = var.container_port
        protocol    = "UDP"
      }
    }

    dynamic "port" {
      for_each = var.enable_tcp ? [1] : []
      content {
        name        = "syslog-tcp"
        port        = var.service_port
        target_port = var.container_port
        protocol    = "TCP"
      }
    }
  }
}
