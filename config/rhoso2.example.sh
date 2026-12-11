#!/bin/bash
# Example RHOSO Instance 2 Configuration File
#
# Companion to config/rhoso1.example.sh — forms a consistent pair of two
# instances with disjoint subnets, non-overlapping MetalLB pools and unique
# EDPM nodes. See rhoso1.example.sh for the full option reference; this file
# only documents what MUST differ between two instances on the same cluster.
#
# Usage:
#   1. Copy this file: cp config/rhoso2.example.sh config/rhoso2.local.sh
#   2. Edit rhoso2.local.sh with your values
#   3. Source it: source config/rhoso2.local.sh
#   4. Deploy: make instance
#
# MUST differ from every other instance on this cluster:
#   - NAMESPACE
#   - All NETWORK_*_ADDRESS_PREFIX subnets (pattern: 172.[16+INSTANCE].[VLAN])
#   - NNCP_CTLPLANE_IP_ADDRESS_SUFFIX (instance N anchor = .9+N)
#   - CTLPLANE_METALLB_POOL range (instance N slice = .(70+10N)-(79+10N))
#   - DATAPLANE_COMPUTE_0_IP/_NAME (its own EDPM VM, slice .215+ and suffix 10+)

# ============================================================================
# REQUIRED CONFIGURATION - unique per instance
# ============================================================================

# Namespace (MUST differ from instance 1)
export NAMESPACE="rhoso2"

# ============================================================================
# NETWORK ADDRESSING - 172.18.X.0/24 range (disjoint from instance 1's 172.17.X)
# ============================================================================

# Ctlplane Network: instance 2's own /24 (legacy shared 192.168.122.0/24 is
# instance 1's); the shared subnet is sliced per instance
export NNCP_CTLPLANE_IP_ADDRESS_PREFIX="192.168.122"
export NNCP_CTLPLANE_IP_ADDRESS_SUFFIX="11"

# Internal API Network (VLAN 20)
export NETWORK_INTERNALAPI_ADDRESS_PREFIX="172.18.20"

# Storage Network (VLAN 21)
export NETWORK_STORAGE_ADDRESS_PREFIX="172.18.21"

# Tenant Network (VLAN 22)
export NETWORK_TENANT_ADDRESS_PREFIX="172.18.22"

# Storage Management Network (VLAN 23)
export NETWORK_STORAGEMGMT_ADDRESS_PREFIX="172.18.23"

# Designate Network (VLAN 25)
export NETWORK_DESIGNATE_ADDRESS_PREFIX="172.18.25"

# Designate External Network (VLAN 26)
export NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX="172.18.26"

# ============================================================================
# METALLB IP POOLS - unique per instance
# ============================================================================

# Ctlplane VIPs (inside instance 2's own /24)
export CTLPLANE_METALLB_POOL="192.168.122.90-192.168.122.99"

# ============================================================================
# DATA PLANE - unique per instance
# ============================================================================
# EDPM compute node: its own VM (unique libvirt name across instances),
# IP inside instance 2's .210+ slice
export DATAPLANE_COMPUTE_IP="192.168.122.215"
export DATAPLANE_COMPUTE_0_IP="192.168.122.215"
export DATAPLANE_COMPUTE_0_NAME="edpm-compute-10"

# ============================================================================
# OPTIONAL - instance-specific overrides of Makefile defaults
# ============================================================================

# DNS for EDPM firstboot config (libvirt dnsmasq; answers all virbr0 subnets)
# export EDPM_DNS_SERVER="192.168.122.1"

# EDPM VM sizing (Makefile defaults: 8 vCPUs / 20 GiB RAM / 70 GB disk)
# export EDPM_VCPUS="8"
# export EDPM_RAM="20"
# export EDPM_DISK="70"

# EDPM nodes per instance (Makefile default: 1). Node i gets
# DATAPLANE_COMPUTE_0_IP+i and the name edpm-compute-<suffix+i>:
#   EDPM_TOTAL_NODES=3 → .215, .216, .217 (rhoso2's slice)
# export EDPM_TOTAL_NODES="2"


# ============================================================================
# POST-SOURCE MESSAGE
# ============================================================================

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    echo "ERROR: This script must be sourced, not executed"
    echo "Usage: source ${BASH_SOURCE[0]}"
    exit 1
fi

echo "RHOSO instance 2 configuration loaded from: ${BASH_SOURCE[0]}"
echo ""
echo "Configuration summary:"
echo "  * Namespace:           ${NAMESPACE}"
echo "  * Ctlplane (shared):   ${NNCP_CTLPLANE_IP_ADDRESS_PREFIX}.0/24 (anchor .${NNCP_CTLPLANE_IP_ADDRESS_SUFFIX})"
echo "  * Ctlplane VIP pool:   ${CTLPLANE_METALLB_POOL}"
echo "  * Internal API:        ${NETWORK_INTERNALAPI_ADDRESS_PREFIX}.0/24"
echo "  * Storage:             ${NETWORK_STORAGE_ADDRESS_PREFIX}.0/24"
echo "  * Tenant:              ${NETWORK_TENANT_ADDRESS_PREFIX}.0/24"
echo "  * StorageMgmt:         ${NETWORK_STORAGEMGMT_ADDRESS_PREFIX}.0/24"
echo ""
echo "To deploy:       make instance"
echo "To deploy EDPM:  make edpm"
echo "To verify:       make verify"
echo "To remove:       make clean-instance"
echo ""
