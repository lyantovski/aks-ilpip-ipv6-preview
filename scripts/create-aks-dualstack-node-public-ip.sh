#!/bin/bash
# =============================================================================
# AKS Cluster - Dual-Stack Node Public IP Prefix Preview
# =============================================================================
# Creates:
#   - Resource group
#   - User-assigned managed identity
#   - Dual-stack VNet + AKS subnet
#   - Optional NSG associated to the AKS subnet
#   - One IPv4 Public IP Prefix and one IPv6 Public IP Prefix
#   - AKS cluster with:
#       * Azure CNI Overlay
#       * dual-stack pod/service CIDRs
#       * system node pool using node public IPs from the created prefixes
#       * user node pool using node public IPs from the same prefixes
#
# Preview requirement:
#   Microsoft.ContainerService/NodePublicIPv6PrefixPreview must be Registered.
#
# Notes:
#   - The preview-only flag is: --node-public-ip-prefix-ids
#   - This script installs or updates the aks-preview extension because the
#     dual-stack node public IP prefix flag currently lives there.
#   - Provide valid IPv6 VNet/subnet ranges for your environment before running.
#     The script intentionally does not invent those values for you.
# =============================================================================

set -euo pipefail
export MSYS_NO_PATHCONV=1

log() {
  echo "==> $*"
}

note() {
  echo "  --> $*"
}

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

require_command() {
  local command_name="$1"
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found on PATH: $command_name"
}

require_non_empty() {
  local variable_name="$1"
  local variable_value="$2"
  [[ -n "$variable_value" ]] || fail "Required variable '$variable_name' is empty. Export it before running the script."
}

to_bool() {
  case "${1,,}" in
    true|1|yes|y) return 0 ;;
    false|0|no|n) return 1 ;;
    *) fail "Boolean value expected, got '$1'" ;;
  esac
}

# -----------------------------------------------------------------------------
# Configuration - override with environment variables before running the script.
# -----------------------------------------------------------------------------
RG="${RG:-rg-aks-ipv6-preview}"
LOCATION="${LOCATION:-swedencentral}"
CLUSTER="${CLUSTER:-aks-ipv6-preview}"
K8S_VERSION="${K8S_VERSION:-}"

VNET="${VNET:-vnet-aks-ipv6-preview}"
SUBNET_AKS="${SUBNET_AKS:-snet-aks}"
NSG="${NSG:-nsg-aks-ipv6-preview}"
CREATE_NSG="${CREATE_NSG:-true}"

IDENTITY_NAME="${IDENTITY_NAME:-id-aks-ipv6-preview}"

VNET_IPV4_CIDR="${VNET_IPV4_CIDR:-10.90.0.0/16}"
AKS_SUBNET_IPV4_CIDR="${AKS_SUBNET_IPV4_CIDR:-10.90.0.0/22}"

# Azure VNet/subnet IPv6 ranges should be explicitly supplied by the operator.
VNET_IPV6_CIDR="${VNET_IPV6_CIDR:-}"
AKS_SUBNET_IPV6_CIDR="${AKS_SUBNET_IPV6_CIDR:-}"

POD_CIDRS="${POD_CIDRS:-192.168.0.0/16,fd12:3456:789a:10::/64}"
SERVICE_CIDRS="${SERVICE_CIDRS:-172.16.0.0/16,fd12:3456:789a:2::/108}"
DNS_SERVICE_IP="${DNS_SERVICE_IP:-172.16.0.10}"

IPV4_PREFIX_NAME="${IPV4_PREFIX_NAME:-pipfx-aks-node-v4}"
IPV6_PREFIX_NAME="${IPV6_PREFIX_NAME:-pipfx-aks-node-v6}"
IPV4_PREFIX_LENGTH="${IPV4_PREFIX_LENGTH:-28}"
IPV6_PREFIX_LENGTH="${IPV6_PREFIX_LENGTH:-124}"

SYSTEM_POOL_NAME="${SYSTEM_POOL_NAME:-system}"
SYSTEM_NODE_COUNT="${SYSTEM_NODE_COUNT:-2}"
SYSTEM_MIN_COUNT="${SYSTEM_MIN_COUNT:-2}"
SYSTEM_MAX_COUNT="${SYSTEM_MAX_COUNT:-3}"
SYSTEM_VM_SIZE="${SYSTEM_VM_SIZE:-Standard_D4s_v5}"
SYSTEM_MAX_PODS="${SYSTEM_MAX_PODS:-50}"
SYSTEM_OS_SKU="${SYSTEM_OS_SKU:-Ubuntu2204}"

USER_POOL_NAME="${USER_POOL_NAME:-user}"
USER_NODE_COUNT="${USER_NODE_COUNT:-2}"
USER_MIN_COUNT="${USER_MIN_COUNT:-2}"
USER_MAX_COUNT="${USER_MAX_COUNT:-6}"
USER_VM_SIZE="${USER_VM_SIZE:-Standard_D4s_v5}"
USER_MAX_PODS="${USER_MAX_PODS:-50}"
USER_OS_SKU="${USER_OS_SKU:-Ubuntu2204}"

ENABLE_ZONE_REDUNDANCY="${ENABLE_ZONE_REDUNDANCY:-true}"
ENABLE_OIDC_ISSUER="${ENABLE_OIDC_ISSUER:-true}"
ENABLE_WORKLOAD_IDENTITY="${ENABLE_WORKLOAD_IDENTITY:-true}"

CLUSTER_TAGS=(
  "scenario=ipv6-preview"
  "networking=dualstack"
  "nodePublicIpPrefixes=ipv4-ipv6"
  "managed-by=az-cli"
)

SYSTEM_POOL_TAGS=(
  "pool=system"
  "nodePublicIpPrefixes=enabled"
)

USER_POOL_TAGS=(
  "pool=user"
  "nodePublicIpPrefixes=enabled"
)

USER_POOL_LABELS=(
  "role=user"
  "network=dualstack"
)

ZONE_ARGS=()
K8S_VERSION_ARGS=()

OIDC_ARGS=()
if to_bool "$ENABLE_OIDC_ISSUER"; then
  OIDC_ARGS+=(--enable-oidc-issuer)
fi

WORKLOAD_IDENTITY_ARGS=()
if to_bool "$ENABLE_WORKLOAD_IDENTITY"; then
  WORKLOAD_IDENTITY_ARGS+=(--enable-workload-identity)
fi

supports_zones_for_vm_size() {
  local vm_size="$1"
  local zones

  zones=$(az vm list-skus \
    --location "$LOCATION" \
    --size "$vm_size" \
    --resource-type virtualMachines \
    --query "[0].locationInfo[0].zones" \
    -o tsv 2>/dev/null | tr -d '\r')

  [[ -n "$zones" ]]
}

# -----------------------------------------------------------------------------
# Pre-flight checks
# -----------------------------------------------------------------------------
log "[1/11] Validating prerequisites"
require_command az

require_non_empty VNET_IPV6_CIDR "$VNET_IPV6_CIDR"
require_non_empty AKS_SUBNET_IPV6_CIDR "$AKS_SUBNET_IPV6_CIDR"

az account show >/dev/null 2>&1 || fail "Azure CLI is not logged in. Run 'az login' first."

az config set extension.use_dynamic_install=yes_without_prompt >/dev/null

if ! az extension show --name aks-preview >/dev/null 2>&1; then
  note "Installing aks-preview extension"
  az extension add --name aks-preview --upgrade >/dev/null
else
  note "Updating aks-preview extension"
  az extension update --name aks-preview >/dev/null
fi

FEATURE_STATE=$(az feature show \
  --namespace Microsoft.ContainerService \
  --name NodePublicIPv6PrefixPreview \
  --query properties.state \
  -o tsv | tr -d '\r')

[[ "$FEATURE_STATE" == "Registered" ]] || fail "NodePublicIPv6PrefixPreview is not Registered in this subscription."

az provider register --namespace Microsoft.ContainerService >/dev/null
az provider register --namespace Microsoft.Network >/dev/null

TOTAL_MAX_NODES=$((SYSTEM_MAX_COUNT + USER_MAX_COUNT))
note "Ensure the prefix sizes can cover the maximum total node count: $TOTAL_MAX_NODES"

if [[ -n "$K8S_VERSION" ]]; then
  K8S_VERSION_ARGS=(--kubernetes-version "$K8S_VERSION")
else
  note "K8S_VERSION is not set, letting AKS choose the default GA version for $LOCATION"
fi

if to_bool "$ENABLE_ZONE_REDUNDANCY"; then
  if supports_zones_for_vm_size "$SYSTEM_VM_SIZE" && supports_zones_for_vm_size "$USER_VM_SIZE"; then
    ZONE_ARGS=(--zones 1 2 3)
  else
    note "Skipping availability zones because the selected VM size is not zonal in $LOCATION"
  fi
fi

# -----------------------------------------------------------------------------
# Resource group
# -----------------------------------------------------------------------------
log "[2/11] Creating resource group: $RG"
if ! az group show --name "$RG" >/dev/null 2>&1; then
  az group create \
    --name "$RG" \
    --location "$LOCATION" \
    --tags "${CLUSTER_TAGS[@]}" >/dev/null
else
  note "Resource group already exists"
fi

# -----------------------------------------------------------------------------
# User-assigned managed identity
# -----------------------------------------------------------------------------
log "[3/11] Creating user-assigned identity: $IDENTITY_NAME"
if ! az identity show --resource-group "$RG" --name "$IDENTITY_NAME" >/dev/null 2>&1; then
  az identity create \
    --resource-group "$RG" \
    --name "$IDENTITY_NAME" \
    --location "$LOCATION"
  note "Waiting for identity propagation (up to 60s)..."
  for i in $(seq 1 12); do
    sleep 5
    if az identity show --resource-group "$RG" --name "$IDENTITY_NAME" >/dev/null 2>&1; then
      note "Identity is available after $((i * 5))s"
      break
    fi
    note "  Still propagating... ($((i * 5))s)"
    if [[ $i -eq 12 ]]; then
      fail "Identity $IDENTITY_NAME not available after 60s"
    fi
  done
else
  note "Identity already exists"
fi

IDENTITY_ID=$(az identity show \
  --resource-group "$RG" \
  --name "$IDENTITY_NAME" \
  --query id -o tsv | tr -d '\r')

IDENTITY_PRINCIPAL_ID=$(az identity show \
  --resource-group "$RG" \
  --name "$IDENTITY_NAME" \
  --query principalId -o tsv | tr -d '\r')

note "Identity ID: $IDENTITY_ID"

# -----------------------------------------------------------------------------
# VNet, NSG, and subnet
# -----------------------------------------------------------------------------
log "[4/11] Creating dual-stack VNet and AKS subnet"
if ! az network vnet show --resource-group "$RG" --name "$VNET" >/dev/null 2>&1; then
  az network vnet create \
    --resource-group "$RG" \
    --name "$VNET" \
    --location "$LOCATION" \
    --address-prefixes "$VNET_IPV4_CIDR" "$VNET_IPV6_CIDR" >/dev/null
else
  note "VNet already exists"
fi

if to_bool "$CREATE_NSG"; then
  if ! az network nsg show --resource-group "$RG" --name "$NSG" >/dev/null 2>&1; then
    note "Creating NSG: $NSG"
    az network nsg create \
      --resource-group "$RG" \
      --name "$NSG" \
      --location "$LOCATION" >/dev/null
  else
    note "NSG already exists"
  fi
  note "No custom NSG rules are added. AKS can use default NSG rules safely."
fi

if ! az network vnet subnet show --resource-group "$RG" --vnet-name "$VNET" --name "$SUBNET_AKS" >/dev/null 2>&1; then
  az network vnet subnet create \
    --resource-group "$RG" \
    --vnet-name "$VNET" \
    --name "$SUBNET_AKS" \
    --address-prefixes "$AKS_SUBNET_IPV4_CIDR" "$AKS_SUBNET_IPV6_CIDR" >/dev/null
else
  note "AKS subnet already exists"
fi

if to_bool "$CREATE_NSG"; then
  EXISTING_NSG_ID=$(az network vnet subnet show \
    --resource-group "$RG" \
    --vnet-name "$VNET" \
    --name "$SUBNET_AKS" \
    --query networkSecurityGroup.id \
    -o tsv 2>/dev/null | tr -d '\r')

  if [[ -z "$EXISTING_NSG_ID" ]]; then
    note "Associating NSG with subnet"
    az network vnet subnet update \
      --resource-group "$RG" \
      --vnet-name "$VNET" \
      --name "$SUBNET_AKS" \
      --network-security-group "$NSG" >/dev/null
  else
    note "Subnet already has an NSG associated"
  fi
fi

VNET_ID=$(az network vnet show \
  --resource-group "$RG" \
  --name "$VNET" \
  --query id -o tsv | tr -d '\r')

AKS_SUBNET_ID=$(az network vnet subnet show \
  --resource-group "$RG" \
  --vnet-name "$VNET" \
  --name "$SUBNET_AKS" \
  --query id -o tsv | tr -d '\r')

note "Subnet ID: $AKS_SUBNET_ID"

# -----------------------------------------------------------------------------
# RBAC for cluster identity on the VNet
# -----------------------------------------------------------------------------
log "[5/11] Assigning Network Contributor on the VNet to the cluster identity"
if ! az role assignment list \
  --assignee "$IDENTITY_PRINCIPAL_ID" \
  --role "Network Contributor" \
  --scope "$VNET_ID" \
  --query '[0].id' -o tsv 2>/dev/null | grep -q .; then
  az role assignment create \
    --assignee "$IDENTITY_PRINCIPAL_ID" \
    --role "Network Contributor" \
    --scope "$VNET_ID" >/dev/null
  note "Waiting 30s for RBAC propagation"
  sleep 30
else
  note "Role assignment already exists"
fi

# -----------------------------------------------------------------------------
# Public IP prefixes for node public IPs
# -----------------------------------------------------------------------------
log "[6/11] Creating IPv4 and IPv6 Public IP prefixes"
if ! az network public-ip prefix show --resource-group "$RG" --name "$IPV4_PREFIX_NAME" >/dev/null 2>&1; then
  az network public-ip prefix create \
    --resource-group "$RG" \
    --name "$IPV4_PREFIX_NAME" \
    --location "$LOCATION" \
    --length "$IPV4_PREFIX_LENGTH" \
    --version IPv4 >/dev/null
else
  note "IPv4 prefix already exists"
fi

if ! az network public-ip prefix show --resource-group "$RG" --name "$IPV6_PREFIX_NAME" >/dev/null 2>&1; then
  az network public-ip prefix create \
    --resource-group "$RG" \
    --name "$IPV6_PREFIX_NAME" \
    --location "$LOCATION" \
    --length "$IPV6_PREFIX_LENGTH" \
    --version IPv6 >/dev/null
else
  note "IPv6 prefix already exists"
fi

IPV4_PREFIX_ID=$(az network public-ip prefix show \
  --resource-group "$RG" \
  --name "$IPV4_PREFIX_NAME" \
  --query id -o tsv | tr -d '\r')

IPV6_PREFIX_ID=$(az network public-ip prefix show \
  --resource-group "$RG" \
  --name "$IPV6_PREFIX_NAME" \
  --query id -o tsv | tr -d '\r')

NODE_PUBLIC_IP_PREFIX_IDS="$IPV4_PREFIX_ID,$IPV6_PREFIX_ID"
note "Node public IP prefix IDs: $NODE_PUBLIC_IP_PREFIX_IDS"

# -----------------------------------------------------------------------------
# AKS cluster with system node pool
# -----------------------------------------------------------------------------
log "[7/11] Creating AKS cluster with dual-stack networking and system pool"
if ! az aks show --resource-group "$RG" --name "$CLUSTER" >/dev/null 2>&1; then
  az aks create \
    --resource-group "$RG" \
    --name "$CLUSTER" \
    --location "$LOCATION" \
    "${K8S_VERSION_ARGS[@]}" \
    --tier Standard \
    --load-balancer-sku standard \
    --outbound-type loadBalancer \
    --network-plugin azure \
    --network-plugin-mode overlay \
    --ip-families IPv4,IPv6 \
    --pod-cidrs "$POD_CIDRS" \
    --service-cidrs "$SERVICE_CIDRS" \
    --dns-service-ip "$DNS_SERVICE_IP" \
    --vnet-subnet-id "$AKS_SUBNET_ID" \
    --enable-managed-identity \
    --assign-identity "$IDENTITY_ID" \
    --nodepool-name "$SYSTEM_POOL_NAME" \
    --node-count "$SYSTEM_NODE_COUNT" \
    --enable-cluster-autoscaler \
    --min-count "$SYSTEM_MIN_COUNT" \
    --max-count "$SYSTEM_MAX_COUNT" \
    --node-vm-size "$SYSTEM_VM_SIZE" \
    --max-pods "$SYSTEM_MAX_PODS" \
    --node-osdisk-type Managed \
    --node-osdisk-size 128 \
    --os-sku "$SYSTEM_OS_SKU" \
    --nodepool-taints CriticalAddonsOnly=true:NoSchedule \
    --enable-node-public-ip \
    --node-public-ip-prefix-ids "$NODE_PUBLIC_IP_PREFIX_IDS" \
    --auto-upgrade-channel none \
    --node-os-upgrade-channel SecurityPatch \
    --tags "${CLUSTER_TAGS[@]}" \
    "${ZONE_ARGS[@]}" \
    "${OIDC_ARGS[@]}" \
    "${WORKLOAD_IDENTITY_ARGS[@]}" \
    --generate-ssh-keys \
    --yes \
    --no-wait

  az aks wait \
    --resource-group "$RG" \
    --name "$CLUSTER" \
    --created \
    --interval 30 \
    --timeout 3600
else
  note "Cluster already exists"
fi

# -----------------------------------------------------------------------------
# User node pool
# -----------------------------------------------------------------------------
log "[8/11] Adding user node pool with dual-stack node public IP prefixes"
if ! az aks nodepool show \
  --resource-group "$RG" \
  --cluster-name "$CLUSTER" \
  --name "$USER_POOL_NAME" >/dev/null 2>&1; then
  az aks nodepool add \
    --resource-group "$RG" \
    --cluster-name "$CLUSTER" \
    --name "$USER_POOL_NAME" \
    --mode User \
    --node-count "$USER_NODE_COUNT" \
    --enable-cluster-autoscaler \
    --min-count "$USER_MIN_COUNT" \
    --max-count "$USER_MAX_COUNT" \
    --node-vm-size "$USER_VM_SIZE" \
    --max-pods "$USER_MAX_PODS" \
    --node-osdisk-type Managed \
    --node-osdisk-size 128 \
    --os-sku "$USER_OS_SKU" \
    --vnet-subnet-id "$AKS_SUBNET_ID" \
    --labels "${USER_POOL_LABELS[@]}" \
    --tags "${USER_POOL_TAGS[@]}" \
    --enable-node-public-ip \
    --node-public-ip-prefix-ids "$NODE_PUBLIC_IP_PREFIX_IDS" \
    "${ZONE_ARGS[@]}" \
    --no-wait

  az aks nodepool wait \
    --resource-group "$RG" \
    --cluster-name "$CLUSTER" \
    --name "$USER_POOL_NAME" \
    --created \
    --interval 30 \
    --timeout 3600
else
  note "User node pool already exists"
fi

# -----------------------------------------------------------------------------
# Post-create summary
# -----------------------------------------------------------------------------
log "[9/11] Fetching cluster credentials"
az aks get-credentials \
  --resource-group "$RG" \
  --name "$CLUSTER" \
  --overwrite-existing >/dev/null

log "[10/11] Cluster summary"
az aks show \
  --resource-group "$RG" \
  --name "$CLUSTER" \
  --query '{name:name, location:location, kubernetesVersion:kubernetesVersion, provisioningState:provisioningState, nodeResourceGroup:nodeResourceGroup, subnet:agentPoolProfiles[0].vnetSubnetID}'

log "[11/11] Done"
cat <<EOF

Cluster created successfully.

Resource group:        $RG
Cluster name:          $CLUSTER
Location:              $LOCATION
VNet:                  $VNET
AKS subnet:            $SUBNET_AKS
Managed identity:      $IDENTITY_NAME
IPv4 prefix:           $IPV4_PREFIX_NAME
IPv6 prefix:           $IPV6_PREFIX_NAME
System pool:           $SYSTEM_POOL_NAME
User pool:             $USER_POOL_NAME

Created node public IP prefix IDs:
  IPv4: $IPV4_PREFIX_ID
  IPv6: $IPV6_PREFIX_ID

Important:
  - If you later harden the NSG, keep AzureLoadBalancer and required AKS egress open.
  - Prefix sizes must be large enough for the maximum combined node count across pools.
  - The script uses aks-preview because --node-public-ip-prefix-ids is still exposed there.

EOF