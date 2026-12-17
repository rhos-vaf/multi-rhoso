#!/bin/bash
# Example RHOSO Instance Configuration File
#
# This is the AUTHORITATIVE source for configuration defaults and documentation.
# The Makefile defines shared settings (timeouts, network isolation, EDPM
# sizing, DNS), but this file documents all instance-specific options.
#
# Usage:
#   1. Copy this file: cp config/rhoso1.example.sh config/rhoso1.local.sh
#   2. Edit rhoso1.local.sh with your values
#   3. Source it: source config/rhoso1.local.sh
#   4. Deploy: make instance
#
# The per-instance values in this example form a consistent pair with
# config/rhoso2.example.sh (disjoint subnets, non-overlapping pools,
# unique EDPM nodes). Keep the pairs consistent or nothing will deploy.

# ============================================================================
# REQUIRED CONFIGURATION - unique per instance
# ============================================================================

# Namespace: any name (openstack, rhoso1, production, ...)
export NAMESPACE="rhoso1"

# ============================================================================
# NETWORK ADDRESSING - unique per instance, non-overlapping with all others
# ============================================================================
# Pattern: VLAN subnets are per-instance: 172.[16+INSTANCE].[VLAN].0/24
#          (instance 1 = 172.17.X, instance 2 = 172.18.X, ...).
# CTLPLANE is the SHARED 192.168.122.0/24 (the libvirt default network),
# sliced per instance - see CONFIGURATION.md for the full allocation table:
#   anchors .10-.14   (instance N = .9+N)
#   pods    .30-.70   (shared window, whereabouts deduplicates globally)
#   pools   .80-.129  (instance N = .(70+10N) .. .(79+10N))
#   EDPM    .205-.254 (instance N = .(195+10N) .. .(204+10N), 10 per instance)
#   VMs     edpm-compute-<10*(N-1)+i> (10-wide suffix blocks per instance)
# Slices are disjoint by construction - instances cannot collide.

# Ctlplane Network (shared 192.168.122.0/24, sliced)
export NNCP_CTLPLANE_IP_ADDRESS_PREFIX="192.168.122"
export NNCP_CTLPLANE_IP_ADDRESS_SUFFIX="10"            # node anchor IP (instance N = .9+N)

# Internal API Network (VLAN 20)
export NETWORK_INTERNALAPI_ADDRESS_PREFIX="172.17.20"

# Storage Network (VLAN 21)
export NETWORK_STORAGE_ADDRESS_PREFIX="172.17.21"

# Tenant Network (VLAN 22)
export NETWORK_TENANT_ADDRESS_PREFIX="172.17.22"

# Storage Management Network (VLAN 23)
export NETWORK_STORAGEMGMT_ADDRESS_PREFIX="172.17.23"

# Designate Network (VLAN 25)
export NETWORK_DESIGNATE_ADDRESS_PREFIX="172.17.25"

# Designate External Network (VLAN 26)
export NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX="172.17.26"

# ============================================================================
# METALLB IP POOLS - unique per instance
# ============================================================================
# Ctlplane VIPs (inside this instance's /24)
export CTLPLANE_METALLB_POOL="192.168.122.80-192.168.122.89"

# ============================================================================
# DATA PLANE - unique per instance
# ============================================================================
# EDPM compute node (IP inside this instance's .210+ slice; hostname must
# match the VM created by `make edpm`)
export DATAPLANE_COMPUTE_IP="192.168.122.205"
export DATAPLANE_COMPUTE_0_IP="192.168.122.205"
export DATAPLANE_COMPUTE_0_NAME="edpm-compute-0"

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
#   EDPM_TOTAL_NODES=3 → .205, .206, .207 (rhoso1's slice)
# export EDPM_TOTAL_NODES="2"


# ============================================================================
# POST-SOURCE MESSAGE
# ============================================================================

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    echo "ERROR: This script must be sourced, not executed"
    echo "Usage: source ${BASH_SOURCE[0]}"
    exit 1
fi

echo "RHOSO instance configuration loaded from: ${BASH_SOURCE[0]}"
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
