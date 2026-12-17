#!/bin/bash
#
# Add secondary IP addresses to the shared NNCP for this instance.
# Required when deploying multiple RHOSO instances that share the same VLANs
# and ctlplane but use different IP subnets / slices.
#
# Usage: bash scripts/add-nncp-secondary-ips.sh
#
# Environment (from the sourced instance config):
#   NETWORK_INTERNALAPI_ADDRESS_PREFIX (VLAN 20)
#   NETWORK_STORAGE_ADDRESS_PREFIX     (VLAN 21)
#   NETWORK_TENANT_ADDRESS_PREFIX      (VLAN 22)
#   NETWORK_STORAGEMGMT_ADDRESS_PREFIX (VLAN 23)
#   NETWORK_DESIGNATE_ADDRESS_PREFIX   (VLAN 25)
#   NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX (VLAN 26)
#   NNCP_CTLPLANE_IP_ADDRESS_PREFIX/SUFFIX (anchor appended to the bridge)
#
# All interface indices are resolved BY NAME at runtime: the nmstate
# mutating webhook reorders the interface list, so generation-order indices
# are never stable.

set -e

if [ -z "${NAMESPACE}" ]; then
    echo "ERROR: NAMESPACE must be set"
    echo "Please source your instance config file first (e.g. source config/rhoso2.example.sh)"
    exit 1
fi

if [ -z "${NETWORK_INTERNALAPI_ADDRESS_PREFIX}" ]; then
    echo "ERROR: NETWORK_INTERNALAPI_ADDRESS_PREFIX must be set"
    exit 1
fi

NNCP_NAME=${NNCP_NAME:-enp6s0-crc}
BRIDGE_NAME=${NNCP_BRIDGE:-ospbr}
IFACE=${NNCP_INTERFACE:-enp6s0}
CTLPLANE_SECONDARY_IP="${NNCP_CTLPLANE_IP_ADDRESS_PREFIX:-192.168.122}.${NNCP_CTLPLANE_IP_ADDRESS_SUFFIX:-10}"

echo "=========================================="
echo "Adding Secondary IPs to NNCP"
echo "=========================================="
echo "Namespace: ${NAMESPACE}"
echo "NNCP: ${NNCP_NAME}"
echo "InternalAPI: ${NETWORK_INTERNALAPI_ADDRESS_PREFIX}.5/24"
echo "Storage: ${NETWORK_STORAGE_ADDRESS_PREFIX}.5/24"
echo "Tenant: ${NETWORK_TENANT_ADDRESS_PREFIX}.5/24"
echo "StorageMgmt: ${NETWORK_STORAGEMGMT_ADDRESS_PREFIX}.5/24"
echo "Designate: ${NETWORK_DESIGNATE_ADDRESS_PREFIX}.5/24"
echo "DesignateExt: ${NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX}.5/24"
echo "Ctlplane: ${CTLPLANE_SECONDARY_IP}/24 (on ${BRIDGE_NAME})"
echo "=========================================="
echo ""

if ! oc get nncp ${NNCP_NAME} &>/dev/null; then
    echo "ERROR: NNCP ${NNCP_NAME} not found"
    echo "Available NNCPs:"
    oc get nncp
    exit 1
fi

# Resolve an interface's index in the NNCP by name (order is not stable:
# the nmstate webhook reorders the interface list)
iface_index() {
    oc get nncp ${NNCP_NAME} -o json | jq -r --arg n "$1" \
        '.spec.desiredState.interfaces | to_entries[] | select(.value.name == $n) | .key' | head -n1
}

# Check whether an IP exists on a named interface, and record its index
declare -A IDX
declare -A EXISTS
missing=false

check_iface() {
    local label=$1 ifname=$2 ip=$3
    local index
    index=$(iface_index "${ifname}")
    if [ -z "${index}" ]; then
        echo "○ ${label}: interface ${ifname} not in NNCP - skipping"
        EXISTS[${label}]=skip
        return
    fi
    IDX[${label}]=${index}
    local ips
    ips=$(oc get nncp ${NNCP_NAME} -o jsonpath="{.spec.desiredState.interfaces[${index}].ipv4.address[*].ip}" 2>/dev/null || echo "")
    if echo "${ips}" | grep -q "${ip}"; then
        echo "✓ ${label}: ${ip} already exists on ${ifname}"
        EXISTS[${label}]=true
    else
        echo "○ ${label}: ${ip} needs to be added on ${ifname}"
        EXISTS[${label}]=false
        missing=true
    fi
}

check_iface "InternalAPI"  "${IFACE}.20" "${NETWORK_INTERNALAPI_ADDRESS_PREFIX}.5"
check_iface "Storage"      "${IFACE}.21" "${NETWORK_STORAGE_ADDRESS_PREFIX}.5"
check_iface "Tenant"       "${IFACE}.22" "${NETWORK_TENANT_ADDRESS_PREFIX}.5"
check_iface "StorageMgmt"  "${IFACE}.23" "${NETWORK_STORAGEMGMT_ADDRESS_PREFIX}.5"
check_iface "Designate"    "${IFACE}.25" "${NETWORK_DESIGNATE_ADDRESS_PREFIX}.5"
check_iface "DesignateExt" "${IFACE}.26" "${NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX}.5"
check_iface "Ctlplane"     "${BRIDGE_NAME}" "${CTLPLANE_SECONDARY_IP}"

if [ "${missing}" = false ]; then
    echo ""
    echo "=========================================="
    echo "✅ All secondary IPs already configured!"
    echo "=========================================="
    echo "No changes needed for namespace: ${NAMESPACE}"
    echo ""
    exit 0
fi

# Patch the NNCP, using the name-resolved indices
echo ""
echo "Adding missing secondary IPs..."

PATCH_OPS="["
first=true

add_op() {
    local label=$1 ip=$2
    if [ "${EXISTS[${label}]}" != "false" ]; then
        return
    fi
    if [ "${first}" = false ]; then
        PATCH_OPS+=","
    fi
    PATCH_OPS+="
  {\"op\": \"add\", \"path\": \"/spec/desiredState/interfaces/${IDX[${label}]}/ipv4/address/-\",
   \"value\": {\"ip\": \"${ip}\", \"prefix-length\": 24}}"
    first=false
}

add_op "InternalAPI"  "${NETWORK_INTERNALAPI_ADDRESS_PREFIX}.5"
add_op "Storage"      "${NETWORK_STORAGE_ADDRESS_PREFIX}.5"
add_op "Tenant"       "${NETWORK_TENANT_ADDRESS_PREFIX}.5"
add_op "StorageMgmt"  "${NETWORK_STORAGEMGMT_ADDRESS_PREFIX}.5"
add_op "Designate"    "${NETWORK_DESIGNATE_ADDRESS_PREFIX}.5"
add_op "DesignateExt" "${NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX}.5"
add_op "Ctlplane"     "${CTLPLANE_SECONDARY_IP}"
PATCH_OPS+="]"

# Capture the pre-patch condition timestamp: the controller only updates
# status.conditions on reconciliation, so a condition whose lastTransitionTime
# predates the patch belongs to the pre-patch generation and must not
# satisfy the readiness wait.
PRE_TS=$(oc get nncp ${NNCP_NAME} -o jsonpath='{.status.conditions[0].lastTransitionTime}')

echo "Applying NNCP patch..."
oc patch nncp ${NNCP_NAME} --type=json -p "${PATCH_OPS}"

echo ""
echo "Waiting for NNCP to reconcile (post-patch generation)..."
PRE_TS_FILE=$(mktemp)
echo "${PRE_TS}" > "${PRE_TS_FILE}"
timeout 240s env PRE_TS_FILE="${PRE_TS_FILE}" NNCP_NAME="${NNCP_NAME}" bash -c '
    pre_ts=$(cat "$PRE_TS_FILE")
    while :; do
        ts=$(oc get nncp "$NNCP_NAME" -o jsonpath="{.status.conditions[0].lastTransitionTime}" 2>/dev/null)
        reason=$(oc get nncp "$NNCP_NAME" -o jsonpath="{.status.conditions[0].reason}" 2>/dev/null)
        if [ -n "$ts" ] && [ "$ts" != "$pre_ts" ] && [ "$reason" = "SuccessfullyConfigured" ]; then
            exit 0
        fi
        sleep 10
    done' || { echo "ERROR: NNCP did not reconcile to SuccessfullyConfigured"; exit 1; }
rm -f "${PRE_TS_FILE}"
echo ""
echo "✅ Secondary IPs added for namespace: ${NAMESPACE}"
