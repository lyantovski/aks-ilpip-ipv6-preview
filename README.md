# AKS Dual-Stack Node Public IP Prefix Preview

This folder contains a Bash script that creates an AKS cluster in Azure with:

- dual-stack networking for pods and services
- one system pool and one user pool
- node public IPs enabled
- separate IPv4 and IPv6 public IP prefixes attached to the node pools
- user-assigned managed identity

The main entry point is [create-aks-dualstack-node-public-ip.sh](c:/Git/myaks/customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh).

## What the Script Creates

By default, the script creates these resources in `swedencentral`:

- resource group: `rg-aks-ipv6-preview`
- cluster: `aks-ipv6-preview`
- VNet: `vnet-aks-ipv6-preview`
- subnet: `snet-aks`
- NSG: `nsg-aks-ipv6-preview`
- managed identity: `id-aks-ipv6-preview`
- IPv4 node public prefix: `pipfx-aks-node-v4`
- IPv6 node public prefix: `pipfx-aks-node-v6`
- system pool: `system`
- user pool: `user`

## Prerequisites

You need:

- Azure CLI installed and signed in
- permission to create AKS, networking, managed identity, and role assignments
- `bash` available on the machine where you run the script
- the AKS preview feature `Microsoft.ContainerService/NodePublicIPv6PrefixPreview` registered in the subscription

Optional but recommended:

- `kubectl` installed for post-deployment validation

## One-Time Azure Setup

Sign in:

```powershell
az login
az account set --subscription <subscription-id-or-name>
```

Register the preview feature and providers:

```powershell
az extension add --name aks-preview --upgrade

az feature register \
  --namespace Microsoft.ContainerService \
  --name NodePublicIPv6PrefixPreview

az feature show \
  --namespace Microsoft.ContainerService \
  --name NodePublicIPv6PrefixPreview \
  --query properties.state -o tsv

az provider register --namespace Microsoft.ContainerService
az provider register --namespace Microsoft.Network

az provider show --namespace Microsoft.ContainerService --query "registrationState" --output tsv
az provider show --namespace Microsoft.Network --query "registrationState" --output tsv
```

Wait until the feature state returns `Registered` and both provider commands return `Registered` before running the script.

## Required Network Inputs

You must provide non-empty IPv6 ranges for:

- `VNET_IPV6_CIDR`
- `AKS_SUBNET_IPV6_CIDR`

Example values used successfully in this repo:

```text
VNET_IPV6_CIDR=fd12:3456:789a::/48
AKS_SUBNET_IPV6_CIDR=fd12:3456:789a:1::/64
```

Important constraints:

- the AKS subnet CIDR must be inside the VNet CIDR
- the pod CIDRs must not overlap the subnet CIDRs
- the service CIDRs must not overlap the VNet or subnet CIDRs
- the public prefix sizes must be large enough for the combined maximum node count across pools

Current script defaults:

- pod CIDRs: `192.168.0.0/16,fd12:3456:789a:10::/64`
- service CIDRs: `172.16.0.0/16,fd12:3456:789a:2::/108`
- DNS service IP: `172.16.0.10`

## Run the Script

From the repository root, use the working invocation below.

PowerShell:

```powershell
bash -c "VNET_IPV6_CIDR='fd12:3456:789a::/48' AKS_SUBNET_IPV6_CIDR='fd12:3456:789a:1::/64' bash customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh"
```

Git Bash or WSL:

```bash
export VNET_IPV6_CIDR='fd12:3456:789a::/48'
export AKS_SUBNET_IPV6_CIDR='fd12:3456:789a:1::/64'

bash customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh
```

## PowerShell Note

Do not rely on this pattern when calling the Bash script from PowerShell:

```powershell
$env:VNET_IPV6_CIDR = "..."
$env:AKS_SUBNET_IPV6_CIDR = "..."
bash customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh
```

In this environment, the reliable form was the inline `bash -c` command shown above.

## Useful Overrides

The script supports environment variable overrides. The table below shows the main variables and their current defaults.

| Variable | Default value |
| --- | --- |
| `RG` | `rg-aks-ipv6-preview` |
| `LOCATION` | `swedencentral` |
| `CLUSTER` | `aks-ipv6-preview` |
| `K8S_VERSION` | empty, AKS picks the default GA version |
| `VNET` | `vnet-aks-ipv6-preview` |
| `SUBNET_AKS` | `snet-aks` |
| `NSG` | `nsg-aks-ipv6-preview` |
| `CREATE_NSG` | `true` |
| `IDENTITY_NAME` | `id-aks-ipv6-preview` |
| `VNET_IPV4_CIDR` | `10.90.0.0/16` |
| `AKS_SUBNET_IPV4_CIDR` | `10.90.0.0/22` |
| `VNET_IPV6_CIDR` | required, no default |
| `AKS_SUBNET_IPV6_CIDR` | required, no default |
| `POD_CIDRS` | `192.168.0.0/16,fd12:3456:789a:10::/64` |
| `SERVICE_CIDRS` | `172.16.0.0/16,fd12:3456:789a:2::/108` |
| `DNS_SERVICE_IP` | `172.16.0.10` |
| `IPV4_PREFIX_NAME` | `pipfx-aks-node-v4` |
| `IPV6_PREFIX_NAME` | `pipfx-aks-node-v6` |
| `IPV4_PREFIX_LENGTH` | `28` |
| `IPV6_PREFIX_LENGTH` | `124` |
| `SYSTEM_POOL_NAME` | `system` |
| `SYSTEM_NODE_COUNT` | `2` |
| `SYSTEM_MIN_COUNT` | `2` |
| `SYSTEM_MAX_COUNT` | `3` |
| `SYSTEM_VM_SIZE` | `Standard_D4s_v5` |
| `SYSTEM_MAX_PODS` | `50` |
| `SYSTEM_OS_SKU` | `Ubuntu2204` |
| `USER_POOL_NAME` | `user` |
| `USER_NODE_COUNT` | `2` |
| `USER_MIN_COUNT` | `2` |
| `USER_MAX_COUNT` | `6` |
| `USER_VM_SIZE` | `Standard_D4s_v5` |
| `USER_MAX_PODS` | `50` |
| `USER_OS_SKU` | `Ubuntu2204` |
| `ENABLE_ZONE_REDUNDANCY` | `true` |
| `ENABLE_OIDC_ISSUER` | `true` |
| `ENABLE_WORKLOAD_IDENTITY` | `true` |

Example:

```powershell
bash -c "RG='rg-aks-ipv6-demo' CLUSTER='aks-ipv6-demo' LOCATION='swedencentral' VNET_IPV6_CIDR='fd12:3456:789b::/48' AKS_SUBNET_IPV6_CIDR='fd12:3456:789b:1::/64' bash customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh"
```

## What the Script Does

The script performs these steps:

1. validates Azure CLI login and required inputs
2. installs or updates `aks-preview`
3. checks the `NodePublicIPv6PrefixPreview` feature registration
4. creates or reuses the resource group
5. creates or reuses the user-assigned managed identity
6. creates or reuses the VNet, subnet, and optional NSG
7. grants `Network Contributor` on the VNet to the managed identity
8. creates or reuses the IPv4 and IPv6 public IP prefixes
9. creates the AKS cluster and system pool
10. creates the user pool
11. fetches kubeconfig and prints a summary

## Validate the Deployment

After the script completes:

```powershell
kubectl config current-context
kubectl get nodes -o wide
kubectl get nodes -L agentpool -o wide
kubectl get pods -A -o wide
```

Check the cluster summary:

```powershell
az aks show \
  --resource-group rg-aks-ipv6-preview \
  --name aks-ipv6-preview \
  --query "{name:name, provisioningState:provisioningState, kubernetesVersion:kubernetesVersion, nodeResourceGroup:nodeResourceGroup}" -o json
```

Check node public IP allocations in the node resource group:

```powershell
az vmss list-instance-public-ips \
  --resource-group MC_rg-aks-ipv6-preview_aks-ipv6-preview_swedencentral \
  --name aks-user-10829334-vmss -o table
```

## Add a Second User Node Pool with Different Public Prefixes

You can add another user pool after cluster creation and point it at a different IPv4 and IPv6 public prefix pair than the one used by the original `system` and `user` pools.

The flow is:

1. create a new IPv4 public prefix
2. create a new IPv6 public prefix
3. resolve the AKS subnet ID
4. add a new user node pool with `--node-public-ip-prefix-ids` set to the new prefix IDs

Example used successfully for a second user pool named `user2`:

```powershell
$subnetId = az network vnet subnet show \
  --resource-group rg-aks-ipv6-preview \
  --vnet-name vnet-aks-ipv6-preview \
  --name snet-aks \
  --query id -o tsv

az network public-ip prefix create \
  --resource-group rg-aks-ipv6-preview \
  --name pipfx-aks-user2-v4 \
  --location swedencentral \
  --length 28 \
  --version IPv4

az network public-ip prefix create \
  --resource-group rg-aks-ipv6-preview \
  --name pipfx-aks-user2-v6 \
  --location swedencentral \
  --length 124 \
  --version IPv6

$ipv4PrefixId = az network public-ip prefix show \
  --resource-group rg-aks-ipv6-preview \
  --name pipfx-aks-user2-v4 \
  --query id -o tsv

$ipv6PrefixId = az network public-ip prefix show \
  --resource-group rg-aks-ipv6-preview \
  --name pipfx-aks-user2-v6 \
  --query id -o tsv

$prefixIds = "$ipv4PrefixId,$ipv6PrefixId"

az aks nodepool add \
  --resource-group rg-aks-ipv6-preview \
  --cluster-name aks-ipv6-preview \
  --name user2 \
  --mode User \
  --node-count 2 \
  --enable-cluster-autoscaler \
  --min-count 2 \
  --max-count 6 \
  --node-vm-size Standard_D4s_v5 \
  --max-pods 50 \
  --node-osdisk-type Managed \
  --node-osdisk-size 128 \
  --os-sku Ubuntu2204 \
  --vnet-subnet-id $subnetId \
  --labels role=user network=dualstack pool=user2 \
  --tags pool=user2 nodePublicIpPrefixes=enabled \
  --enable-node-public-ip \
  --node-public-ip-prefix-ids $prefixIds \
  --zones 1 2 3
```

Validate the new pool:

```powershell
az aks nodepool list \
  --resource-group rg-aks-ipv6-preview \
  --cluster-name aks-ipv6-preview -o table

kubectl get nodes -L agentpool -o wide

az vmss list-instance-public-ips \
  --resource-group MC_rg-aks-ipv6-preview_aks-ipv6-preview_swedencentral \
  --name aks-user2-18793278-vmss -o table
```

In the successful test run, the original pool used `pipfx-aks-node-v4` and `pipfx-aks-node-v6`, while the new `user2` pool used `pipfx-aks-user2-v4` and `pipfx-aks-user2-v6`.

## Use the Root Host-Network Test Pod for Network Tests

This folder also includes [root-hostnetwork-ssh-pod.yaml](c:/Git/myaks/customers/ipv6-preview-feature/root-hostnetwork-ssh-pod.yaml), a temporary host-network test pod that can be used for network validation from inside the cluster while sharing the node network namespace.

What it is useful for:

- validating that a specific node pool is reachable through its node public IP
- testing inbound connectivity to a node
- checking outbound connectivity from a node network namespace
- running simple network diagnostics from a specific AKS node

The manifest runs with `hostNetwork: true` and includes basic troubleshooting tools such as `curl`, `iproute2`, `iputils-ping`, `net-tools`, `procps`, and `vim`.

Deploy it:

```powershell
kubectl apply -f customers/ipv6-preview-feature/root-hostnetwork-ssh-pod.yaml
kubectl wait --for=condition=Ready pod/root-hostnetwork-ssh --timeout=300s
kubectl get pod root-hostnetwork-ssh -o wide
```

Find the node hosting the pod:

```powershell
kubectl get nodes -L agentpool -o wide
kubectl get pod root-hostnetwork-ssh -o wide
```

Important notes:

- this pod is intended only for temporary testing
- because it uses `hostNetwork: true`, treat it like direct access to the node network stack
- remove it when you finish testing

Cleanup:

```powershell
kubectl delete -f customers/ipv6-preview-feature/root-hostnetwork-ssh-pod.yaml
```

## Troubleshooting

If the script fails early, these are the first things to check:

- `az account show` succeeds
- the preview feature is `Registered`
- `VNET_IPV6_CIDR` and `AKS_SUBNET_IPV6_CIDR` are non-empty
- pod CIDRs do not overlap the subnet CIDRs
- the selected VM sizes support zones in the target region if zone redundancy is enabled

Known runtime behaviors:

- step 1 can take several minutes because the script checks zonal support using `az vm list-skus`
- the script waits for identity and RBAC propagation before AKS creation
- AKS creation and node pool creation are started with `--no-wait`, then the script waits for completion explicitly

## Related Files

- [create-aks-dualstack-node-public-ip.sh](c:/Git/myaks/customers/ipv6-preview-feature/create-aks-dualstack-node-public-ip.sh)
- [root-hostnetwork-ssh-pod.yaml](c:/Git/myaks/customers/ipv6-preview-feature/root-hostnetwork-ssh-pod.yaml)
