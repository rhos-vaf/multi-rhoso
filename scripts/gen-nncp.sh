#!/bin/bash
# Generate the first-instance NNCP: the bridge-anchored shape.
#
# The ctlplane anchor IP lives directly on the ospbr bridge. install_yamls
# moved the anchor to a ctlplane mac-vlan in Nov 2026 (commit 4811782d),
# which breaks EDPM-to-VIP traffic: packets ingress the bridge while the
# subnet route sits on the mac-vlan, and NetworkManager sets strict
# per-interface rp_filter at every activation (no property to change it on
# this build), silently dropping them. Anchoring on the bridge keeps
# ingress and the reverse path on one interface. This is the shape
# upstream multi-rhoso was verified with (its gitops path anchors on the
# bridge too).
#
# Fully owned: no dependency on install_yamls' generation scripts. The
# interface set is fixed (VLANs 20-26, octbr, ospbr); if install_yamls
# changes its NNCP layout, revisit deliberately, not by drift.
#
# Environment (from the sourced instance config + Makefile defaults):
#   NNCP_CTLPLANE_IP_ADDRESS_PREFIX/SUFFIX   anchor = PREFIX.SUFFIX
#   NETWORK_*_ADDRESS_PREFIX                 per-instance VLAN subnets
#   NNCP_INTERFACE / NNCP_BRIDGE             enp6s0 / ospbr
#
# Usage: bash scripts/gen-nncp.sh <output-file>

set -euo pipefail

OUT=${1:?"usage: $0 <output-file>"}
IFACE=${NNCP_INTERFACE:-enp6s0}
BRIDGE=${NNCP_BRIDGE:-ospbr}
CTL_PREFIX=${NNCP_CTLPLANE_IP_ADDRESS_PREFIX:-192.168.122}
CTL_SUFFIX=${NNCP_CTLPLANE_IP_ADDRESS_SUFFIX:-10}
API=${NETWORK_INTERNALAPI_ADDRESS_PREFIX:?}
STO=${NETWORK_STORAGE_ADDRESS_PREFIX:?}
TEN=${NETWORK_TENANT_ADDRESS_PREFIX:?}
SMG=${NETWORK_STORAGEMGMT_ADDRESS_PREFIX:?}
DES=${NETWORK_DESIGNATE_ADDRESS_PREFIX:?}
DEX=${NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX:?}

mkdir -p "$(dirname "$OUT")"

cat > "$OUT" <<EOF
---
apiVersion: nmstate.io/v1
kind: NodeNetworkConfigurationPolicy
metadata:
  name: enp6s0-crc
  labels:
    osp/interface: ${IFACE}
spec:
  nodeSelector:
    kubernetes.io/hostname: crc
    node-role.kubernetes.io/worker: ""
  desiredState:
    interfaces:
    - description: internalapi vlan interface
      name: ${IFACE}.20
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 20
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${API}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: storage vlan interface
      name: ${IFACE}.21
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 21
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${STO}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: tenant vlan interface
      name: ${IFACE}.22
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 22
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${TEN}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: storagemgmt vlan interface
      name: ${IFACE}.23
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 23
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${SMG}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: Octavia vlan host interface
      name: ${IFACE}.24
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 24
    - description: designate vlan interface
      name: ${IFACE}.25
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 25
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${DES}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: designate external vlan interface
      name: ${IFACE}.26
      state: up
      type: vlan
      vlan:
        base-iface: ${IFACE}
        id: 26
        reorder-headers: true
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${DEX}.5
          prefix-length: 24
      ipv6:
        enabled: false
    - description: Configuring bridge octbr
      name: octbr
      state: up
      type: linux-bridge
      mtu: 1500
      bridge:
        options:
          stp:
            enabled: false
        port:
        - name: ${IFACE}.24
          vlan:
            mode: trunk
            trunk-tags:
            - id-range:
                min: 2
                max: 4094
    - description: Configuring Bridge ${BRIDGE} with interface ${IFACE}
      name: ${BRIDGE}
      state: up
      type: linux-bridge
      mtu: 1500
      ipv4:
        enabled: true
        dhcp: false
        address:
        - ip: ${CTL_PREFIX}.${CTL_SUFFIX}
          prefix-length: 24
      ipv6:
        enabled: false
      bridge:
        options:
          stp:
            enabled: false
        port:
        - name: ${IFACE}
          vlan: {}
EOF

echo "NNCP written to ${OUT}"
