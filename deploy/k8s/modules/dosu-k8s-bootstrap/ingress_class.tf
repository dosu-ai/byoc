# EKS Auto Mode: the IngressClass its built-in load balancer controller
# needs, which Auto Mode doesn't make. Cluster-scoped, so the customer's to
# create: dosu-manager can't. The eks module's Ingress names it ("alb").

resource "kubernetes_manifest" "auto_mode_ingress_class_params" {
  count = var.eks_auto_mode_ingress_class ? 1 : 0

  manifest = {
    apiVersion = "eks.amazonaws.com/v1"
    kind       = "IngressClassParams"
    metadata   = { name = "alb", labels = local.labels }
    spec       = { scheme = "internet-facing" }
  }
}

resource "kubernetes_ingress_class_v1" "auto_mode" {
  count = var.eks_auto_mode_ingress_class ? 1 : 0

  metadata {
    name   = "alb"
    labels = local.labels
  }

  spec {
    controller = "eks.amazonaws.com/alb"
    parameters {
      api_group = "eks.amazonaws.com"
      kind      = "IngressClassParams"
      name      = kubernetes_manifest.auto_mode_ingress_class_params[0].manifest.metadata.name
    }
  }
}
