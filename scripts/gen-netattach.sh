#!/bin/bash
# Generate the instance's NetworkAttachmentDefinitions.
#
# Fully owned: no dependency on install_yamls' gen-netatt.sh. Two deliberate
# deviations from upstream's current output, both consequences of the
# bridge-anchored NNCP (see gen-nncp.sh):
#   - the ctlplane NAD's macvlan master is the ospbr bridge (upstream pins
#     it to the ctlplane mac-vlan its own NNCP creates; ours has none, so
#     pods would fail sandbox creation with "Link not found")
#   - no BGP NADs (not used in this deployment)
# The VLAN NADs, the shared ctlplane whereabouts window and the octavia
# NAD match upstream's output exactly.
#
# Environment (from the sourced instance config + Makefile defaults):
#   NAMESPACE                                target namespace
#   NNCP_CTLPLANE_IP_ADDRESS_PREFIX          ctlplane whereabouts range
#   NETWORK_*_ADDRESS_PREFIX                 per-instance VLAN subnets
#   NNCP_INTERFACE / NNCP_BRIDGE             enp6s0 / ospbr
#
# Usage: bash scripts/gen-netattach.sh <output-dir>

set -euo pipefail

OUT=${1:?"usage: $0 <output-dir>"}
NS=${NAMESPACE:?NAMESPACE must be set}
IFACE=${NNCP_INTERFACE:-enp6s0}
BRIDGE=${NNCP_BRIDGE:-ospbr}
CTL=${NNCP_CTLPLANE_IP_ADDRESS_PREFIX:-192.168.122}
API=${NETWORK_INTERNALAPI_ADDRESS_PREFIX:?}
STO=${NETWORK_STORAGE_ADDRESS_PREFIX:?}
TEN=${NETWORK_TENANT_ADDRESS_PREFIX:?}
SMG=${NETWORK_STORAGEMGMT_ADDRESS_PREFIX:?}
DES=${NETWORK_DESIGNATE_ADDRESS_PREFIX:?}
DEX=${NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX:?}

mkdir -p "${OUT}"

# macvlan NAD with a whereabouts .30-.70 window (upstream's shape)
nad_macvlan() {
    local name=$1 master=$2 prefix=$3
    cat > "${OUT}/${name}.yaml" <<EOF
---
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: ${name}
  namespace: ${NS}
spec:
  config: |
    {
      "cniVersion": "0.3.1",
      "name": "${name}",
      "type": "macvlan",
      "master": "${master}",
      "ipam": {
        "type": "whereabouts",
        "range": "${prefix}.0/24",
        "range_start": "${prefix}.30",
        "range_end": "${prefix}.70"
      }
    }
EOF
}

# ctlplane: master is the BRIDGE (our anchor interface), not a ctlplane
# mac-vlan - see the header note
nad_macvlan ctlplane "${BRIDGE}" "${CTL}"
nad_macvlan internalapi "${IFACE}.20" "${API}"
nad_macvlan storage      "${IFACE}.21" "${STO}"
nad_macvlan tenant       "${IFACE}.22" "${TEN}"
nad_macvlan storagemgmt  "${IFACE}.23" "${SMG}"
nad_macvlan designate    "${IFACE}.25" "${DES}"
nad_macvlan designateext "${IFACE}.26" "${DEX}"

# datacentre: bridge NAD over ospbr, no IPAM (upstream's shape)
cat > "${OUT}/datacentre.yaml" <<EOF
---
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: datacentre
  namespace: ${NS}
spec:
  config: |
    {
      "cniVersion": "0.3.1",
      "name": "datacentre",
      "type": "bridge",
      "bridge": "${BRIDGE}",
      "ipam": {}
    }
EOF

# octavia: bridge NAD over octbr with upstream's hardcoded subnet and route
cat > "${OUT}/octavia.yaml" <<EOF
---
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: octavia
  namespace: ${NS}
spec:
  config: |
    {
      "cniVersion": "0.3.1",
      "name": "octavia",
      "type": "bridge",
      "bridge": "octbr",
      "ipam": {
        "type": "whereabouts",
        "range": "172.23.0.0/24",
        "range_start": "172.23.0.30",
        "range_end": "172.23.0.70",
        "routes": [
           {
             "dst": "172.24.0.0/16",
             "gw" : "172.23.0.150"
           }
         ]
      }
    }
EOF

echo "NetworkAttachmentDefinitions written to ${OUT}"
