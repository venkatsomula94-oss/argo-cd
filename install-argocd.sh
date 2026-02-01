#!/bin/bash

# Argo CD Installation Script for EKS
# This script installs Argo CD on an EKS cluster with production-ready configuration

set -e

# Configuration
ARGOCD_NAMESPACE="argocd"
ARGOCD_VERSION="2.9.3"  # Update to latest version as needed
CHART_REPO_URL="https://argoproj.github.io/argo-helm"

echo "========================================"
echo "Argo CD Installation for EKS"
echo "========================================"

# Check prerequisites
echo ""
echo "Checking prerequisites..."
command -v kubectl &> /dev/null || { echo "kubectl is required but not installed."; exit 1; }
command -v helm &> /dev/null || { echo "helm is required but not installed."; exit 1; }

# Get cluster info
CLUSTER_NAME=$(aws eks describe-cluster --region $AWS_REGION --query 'clusters[0].name' --output text 2>/dev/null || echo "eks-cluster")
echo "Installing Argo CD on cluster: $CLUSTER_NAME"

# Create namespace
echo ""
echo "Creating argocd namespace..."
kubectl create namespace $ARGOCD_NAMESPACE --dry-run=client -o yaml | kubectl apply -f -

# Add Argo Helm repository
echo ""
echo "Adding Argo Helm repository..."
helm repo add argo $CHART_REPO_URL
helm repo update

# Install Argo CD using Helm
echo ""
echo "Installing Argo CD..."
helm install argocd argo/argo-cd \
  --namespace $ARGOCD_NAMESPACE \
  --version $ARGOCD_VERSION \
  -f values.yaml

# Wait for Argo CD to be ready
echo ""
echo "Waiting for Argo CD to be ready..."
kubectl rollout status deployment/argocd-server -n $ARGOCD_NAMESPACE --timeout=5m
kubectl rollout status statefulset/argocd-application-controller -n $ARGOCD_NAMESPACE --timeout=5m

# Get admin password
echo ""
echo "========================================"
echo "Argo CD Installation Complete!"
echo "========================================"
echo ""
echo "To access Argo CD:"
echo ""
echo "1. Port forward to the Argo CD server:"
echo "   kubectl port-forward svc/argocd-server -n $ARGOCD_NAMESPACE 8080:443"
echo ""
echo "2. Get the admin password:"
echo "   kubectl -n $ARGOCD_NAMESPACE get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
echo ""
echo "3. Access at: https://localhost:8080"
echo ""
echo "4. For production, expose via LoadBalancer or Ingress (see ingress.yaml)"
echo ""
