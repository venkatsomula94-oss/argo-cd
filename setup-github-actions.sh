#!/bin/bash

################################################################################
# GitHub Actions OIDC Setup for Argo CD on EKS
# 
# This script automates the setup of AWS OIDC provider and IAM role
# for GitHub Actions to deploy Argo CD on EKS
#
# Usage: ./setup-github-actions.sh
################################################################################

set -e

# Color definitions
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Function to print colored output
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[✓]${NC} $1"
}

log_error() {
    echo -e "${RED}[✗]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[!]${NC} $1"
}

# Function to print section headers
print_section() {
    echo ""
    echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
    echo ""
}

# Function to check prerequisites
check_prerequisites() {
    print_section "Checking Prerequisites"
    
    # Check AWS CLI
    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI not found. Please install AWS CLI v2"
        exit 1
    fi
    log_success "AWS CLI found: $(aws --version)"
    
    # Check kubectl
    if ! command -v kubectl &> /dev/null; then
        log_warning "kubectl not found (optional for this setup)"
    else
        log_success "kubectl found: $(kubectl version --client --short)"
    fi
    
    # Check helm
    if ! command -v helm &> /dev/null; then
        log_warning "helm not found (optional for this setup)"
    else
        log_success "helm found: $(helm version --short)"
    fi
    
    # Check jq for JSON processing
    if ! command -v jq &> /dev/null; then
        log_warning "jq not found (will use grep for processing)"
    else
        log_success "jq found"
    fi
}

# Function to get user inputs
get_user_inputs() {
    print_section "Configuration"
    
    # GitHub Organization
    read -p "Enter GitHub Organization (e.g., my-org): " GITHUB_ORG
    if [ -z "$GITHUB_ORG" ]; then
        log_error "GitHub Organization is required"
        exit 1
    fi
    
    # GitHub Repository
    read -p "Enter GitHub Repository (e.g., argo-cd): " GITHUB_REPO
    if [ -z "$GITHUB_REPO" ]; then
        log_error "GitHub Repository is required"
        exit 1
    fi
    
    # AWS Region
    read -p "Enter AWS Region (default: us-east-1): " AWS_REGION
    AWS_REGION=${AWS_REGION:-us-east-1}
    
    # EKS Cluster Name
    read -p "Enter EKS Cluster Name (default: my-eks-cluster): " EKS_CLUSTER_NAME
    EKS_CLUSTER_NAME=${EKS_CLUSTER_NAME:-my-eks-cluster}
    
    # IAM Role Name
    read -p "Enter IAM Role Name (default: GitHubActionsArgoCD): " ROLE_NAME
    ROLE_NAME=${ROLE_NAME:-GitHubActionsArgoCD}
    
    # Get AWS Account ID
    AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
    if [ -z "$AWS_ACCOUNT_ID" ]; then
        log_error "Unable to retrieve AWS Account ID. Check AWS credentials"
        exit 1
    fi
    
    # Display configuration
    echo ""
    log_info "Configuration Summary:"
    echo "  GitHub Organization: $GITHUB_ORG"
    echo "  GitHub Repository: $GITHUB_REPO"
    echo "  AWS Account ID: $AWS_ACCOUNT_ID"
    echo "  AWS Region: $AWS_REGION"
    echo "  EKS Cluster: $EKS_CLUSTER_NAME"
    echo "  IAM Role: $ROLE_NAME"
    echo ""
    
    read -p "Proceed with this configuration? (y/n): " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_error "Setup cancelled"
        exit 1
    fi
}

# Function to create OIDC provider
create_oidc_provider() {
    print_section "Step 1: Creating OIDC Provider"
    
    log_info "Checking for existing OIDC provider..."
    
    PROVIDER_ARN=$(aws iam list-open-id-connect-providers \
        --query 'OpenIDConnectProviderList[?EndpointUrl==`https://token.actions.githubusercontent.com`].Arn' \
        --output text 2>/dev/null)
    
    if [ -n "$PROVIDER_ARN" ]; then
        log_success "OIDC Provider already exists: $PROVIDER_ARN"
        return 0
    fi
    
    log_info "Creating new OIDC provider for GitHub Actions..."
    
    PROVIDER_ARN=$(aws iam create-open-id-connect-provider \
        --url https://token.actions.githubusercontent.com \
        --client-id-list sts.amazonaws.com \
        --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1 \
        --query 'OpenIDConnectProviderArn' \
        --output text 2>/dev/null)
    
    if [ -z "$PROVIDER_ARN" ]; then
        log_error "Failed to create OIDC provider"
        exit 1
    fi
    
    log_success "OIDC Provider created: $PROVIDER_ARN"
}

# Function to create IAM role
create_iam_role() {
    print_section "Step 2: Creating IAM Role"
    
    log_info "Creating trust policy..."
    
    # Create trust policy JSON
    cat > /tmp/trust-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "$PROVIDER_ARN"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": "repo:${GITHUB_ORG}/${GITHUB_REPO}:*"
        }
      }
    }
  ]
}
EOF
    
    log_info "Checking if role already exists..."
    
    if aws iam get-role --role-name $ROLE_NAME &>/dev/null 2>&1; then
        log_success "IAM Role already exists: $ROLE_NAME"
        ROLE_ARN=$(aws iam get-role --role-name $ROLE_NAME --query 'Role.Arn' --output text)
        return 0
    fi
    
    log_info "Creating new IAM role: $ROLE_NAME"
    
    aws iam create-role \
        --role-name $ROLE_NAME \
        --assume-role-policy-document file:///tmp/trust-policy.json \
        --description "Role for GitHub Actions to deploy Argo CD on EKS" \
        2>/dev/null
    
    ROLE_ARN=$(aws iam get-role --role-name $ROLE_NAME --query 'Role.Arn' --output text)
    log_success "IAM Role created: $ROLE_ARN"
    
    # Wait a moment for role to be fully created
    sleep 2
}

# Function to attach policies
attach_policies() {
    print_section "Step 3: Attaching IAM Policies"
    
    log_info "Attaching AmazonEKSClusterPolicy..."
    aws iam attach-role-policy \
        --role-name $ROLE_NAME \
        --policy-arn arn:aws:iam::aws:policy/AmazonEKSClusterPolicy \
        2>/dev/null
    log_success "AmazonEKSClusterPolicy attached"
    
    log_info "Attaching AmazonEC2ContainerRegistryPowerUser..."
    aws iam attach-role-policy \
        --role-name $ROLE_NAME \
        --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser \
        2>/dev/null
    log_success "AmazonEC2ContainerRegistryPowerUser attached"
    
    log_info "Adding inline policy for EKS access..."
    
    cat > /tmp/inline-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "eks:DescribeCluster",
        "eks:ListClusters",
        "eks:DescribeNodegroup",
        "eks:ListNodegroups",
        "eks:AccessKubernetesApi"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "iam:GetRole",
        "iam:ListRolePolicies",
        "iam:PassRole"
      ],
      "Resource": "*"
    }
  ]
}
EOF
    
    aws iam put-role-policy \
        --role-name $ROLE_NAME \
        --policy-name EKSAccessPolicy \
        --policy-document file:///tmp/inline-policy.json \
        2>/dev/null
    
    log_success "Inline EKS access policy added"
}

# Function to display setup completion summary
display_summary() {
    print_section "Setup Complete"
    
    echo -e "${GREEN}✓ GitHub Actions OIDC setup completed successfully!${NC}"
    echo ""
    
    echo -e "${BLUE}1. GitHub Repository Secrets${NC}"
    echo "   Go to: GitHub Repository → Settings → Secrets and variables → Actions"
    echo ""
    echo "   Create these secrets:"
    echo "   - Name: AWS_ACCOUNT_ID"
    echo "     Value: $AWS_ACCOUNT_ID"
    echo ""
    echo "   - Name: AWS_REGION"
    echo "     Value: $AWS_REGION"
    echo ""
    
    echo -e "${BLUE}2. Update Workflow Files${NC}"
    echo "   Edit .github/workflows/*.yml and set:"
    echo ""
    echo "   env:"
    echo "     AWS_REGION: $AWS_REGION"
    echo "     EKS_CLUSTER_NAME: $EKS_CLUSTER_NAME"
    echo ""
    
    echo -e "${BLUE}3. AWS Configuration${NC}"
    echo "   IAM Role ARN: $ROLE_ARN"
    echo "   IAM Role Name: $ROLE_NAME"
    echo "   OIDC Provider ARN: $PROVIDER_ARN"
    echo ""
    
    echo -e "${BLUE}4. Next Steps${NC}"
    echo "   1. Add secrets to GitHub repository"
    echo "   2. Update workflow files with cluster info"
    echo "   3. Push changes to trigger workflows"
    echo "   4. Monitor GitHub Actions runs"
    echo ""
    
    echo -e "${BLUE}5. Verify Setup${NC}"
    echo "   Run: aws iam get-role --role-name $ROLE_NAME"
    echo "   Run: aws iam list-attached-role-policies --role-name $ROLE_NAME"
    echo ""
}

# Function to save configuration
save_configuration() {
    print_section "Saving Configuration"
    
    cat > github-actions-config.env << EOF
# GitHub Actions OIDC Configuration
GITHUB_ORG=$GITHUB_ORG
GITHUB_REPO=$GITHUB_REPO
AWS_ACCOUNT_ID=$AWS_ACCOUNT_ID
AWS_REGION=$AWS_REGION
EKS_CLUSTER_NAME=$EKS_CLUSTER_NAME
ROLE_NAME=$ROLE_NAME
ROLE_ARN=$ROLE_ARN
PROVIDER_ARN=$PROVIDER_ARN
SETUP_DATE=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF
    
    log_success "Configuration saved to: github-actions-config.env"
}

# Function to cleanup temporary files
cleanup() {
    rm -f /tmp/trust-policy.json /tmp/inline-policy.json
}

# Main execution
main() {
    clear
    
    echo -e "${BLUE}"
    cat << "EOF"
╔════════════════════════════════════════════════════════════╗
║   GitHub Actions OIDC Setup for Argo CD on EKS             ║
║   This script automates AWS infrastructure setup           ║
╚════════════════════════════════════════════════════════════╝
EOF
    echo -e "${NC}"
    
    # Run setup steps
    check_prerequisites
    get_user_inputs
    create_oidc_provider
    create_iam_role
    attach_policies
    save_configuration
    display_summary
    cleanup
    
    echo -e "${GREEN}Setup script completed!${NC}"
}

# Trap errors
trap 'log_error "An error occurred"; cleanup; exit 1' ERR

# Run main function
main
