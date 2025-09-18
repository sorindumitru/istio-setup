#!/usr/bin/env bash

set -eu -o pipefail

kind delete cluster || true

kind create cluster --image kindest/node:v1.33.2

helm upgrade --install -n spire-server spire-crds spire-crds --repo https://spiffe.github.io/helm-charts-hardened/ --create-namespace

helm upgrade --install -n spire-server spire spire --repo https://spiffe.github.io/helm-charts-hardened/ --wait --values spire.values

kubectl apply -f - <<EOF
apiVersion: spire.spiffe.io/v1alpha1
kind: ClusterSPIFFEID
metadata:
  name: istio-spiffe-id
spec:
  spiffeIDTemplate: "spiffe://{{ .TrustDomain }}/tier/test/ns/{{ .PodMeta.Namespace }}/sa/{{ .PodSpec.ServiceAccountName }}"
  podSelector:
    matchLabels:
      spiffe.io/spire-managed-identity: "true"
EOF

istioctl install --skip-confirmation -f ./istio.spire

kubectl patch deployment istio-ingressgateway -n istio-system -p '{"spec":{"template":{"metadata":{"labels":{"spiffe.io/spire-managed-identity": "true"}}}}}'

kubectl get crd gateways.gateway.networking.k8s.io &> /dev/null || \
  kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.3.0/standard-install.yaml

kubectl label namespace default istio-injection=enabled

kubectl apply -f <(istioctl kube-inject -f bookinfo.yaml)

exit 0

kubectl apply -f <(istioctl kube-inject -f curl.spire)

kubectl wait pod --for=condition=ready -l app=curl

SPIRE_SERVER_POD=$(kubectl get pod -l statefulset.kubernetes.io/pod-name=spire-server-0 -n spire-server -o jsonpath="{.items[0].metadata.name}")

kubectl exec -t "$SPIRE_SERVER_POD" -n spire-server -c spire-server -- ./bin/spire-server entry show

kubectl get pods -n istio-system

sleep 30

CURL_POD=$(kubectl get pod -l app=curl -o jsonpath="{.items[0].metadata.name}")

echo ${CURL_POD}

istioctl proxy-config secret "$CURL_POD" -o json
istioctl proxy-config secret "$CURL_POD" -o json | jq -r '.dynamicActiveSecrets[0].secret.tlsCertificate.certificateChain.inlineBytes' | base64 --decode > chain.pem
openssl x509 -in chain.pem -text
istioctl proxy-config secret "$CURL_POD" -o json | jq -r '.dynamicActiveSecrets[1].secret.validationContext.customValidatorConfig.typedConfig.trustDomains[0].trustBundle.inlineBytes' | base64 --decode > ca.pem
openssl x509 -in ca.pem -text

kubectl logs ${CURL_POD} --container istio-proxy
