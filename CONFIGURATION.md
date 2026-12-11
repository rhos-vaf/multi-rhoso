# Configuration and Implementation Guide

Configuration and implementation reference for multi-RHOSO: addressing,
segregation model, NNCP/MetalLB behavior, ctlplane
allocation, the control plane pipeline, and host automation.

## Network Addressing

Per-instance VLAN subnets follow `172.[16+N].[VLAN].0/24` (instance N, VLAN
ID as third octet). Up to
[5 instances](https://docs.redhat.com/en/documentation/red_hat_openstack_services_on_openshift/18.0/html-single/deploying_multiple_rhoso_environments_on_a_single_rhocp_cluster/index)
are officially supported per cluster.

| Network | VLAN | Instance N |
|---|---|---|
| Ctlplane | — | `192.168.122.0/24` — **shared**, sliced per instance |
| InternalAPI | 20 | `172.(16+N).20.0/24` |
| Storage | 21 | `172.(16+N).21.0/24` |
| Tenant | 22 | `172.(16+N).22.0/24` |
| StorageMgmt | 23 | `172.(16+N).23.0/24` |
| Designate | 25 | `172.(16+N).25.0/24` |
| DesignateExt | 26 | `172.(16+N).26.0/24` |

VLAN IDs are shared; VLAN subnets differ per instance. The ctlplane is the
libvirt default network, shared by all instances and sliced by function:

| Zone | Range | Instance N |
|---|---|---|
| Gateway | `.1` | libvirt dnsmasq/NAT |
| Node anchors | `.10-.14` | `.9+N` (NNCP suffix) |
| NAD pod window | `.30-.70` | shared; whereabouts deduplicates globally across namespaces |
| MetalLB VIP pools | `.80-.129` | `.(70+10N) … .(79+10N)` (`CTLPLANE_METALLB_POOL`); DNS VIP = first IP |
| NetConfig allocation | `.150-.200` | reserved (netconfig sample dataplane IPAM bookkeeping) |
| EDPM static IPs | `.205-.254` | `.(195+10N) … .(204+10N)` (10 per instance, exactly fits the /24) |

Every functional range is a disjoint slice — instances cannot collide.
Pools are additionally namespace-scoped (`serviceAllocation.namespaces`).

## Network Segregation (not L2 isolation)

| Layer | Mechanism |
|---|---|
| Kubernetes objects | Separate namespaces; NADs and MetalLB pools are namespace-scoped |
| Instance subnets / VIP pools | Distinct per-instance L3 subnets and non-overlapping pools — configuration convention, not enforced |
| Pod network | None: no NetworkPolicies; pods in one namespace can reach ClusterIPs of another |

**Shared (by design):** VLAN IDs and VLAN interfaces — additional instances
attach as secondary IPs on the same `NNCP_INTERFACE.<VLAN>`
(`add-nncp-secondary-ips.sh`), so all instances share one broadcast domain;
an IP conflict crosses instances. The whole ctlplane is one shared subnet
(the libvirt default network) sliced per instance — collision-freedom is
by-slice construction, not enforcement. The NAD IPAM window `.30-.70`
(hardcoded upstream) is one shared window; whereabouts' global IPPool
deduplicates allocations across namespaces.

## NNCP Behavior

The NNCP is a shared cluster resource: the first instance generates it
(`scripts/gen-nncp.sh` — bridge-anchored), and
every additional instance only patches its secondary IPs into the existing
NNCP (`scripts/add-nncp-secondary-ips.sh`): `.5` on each VLAN interface
plus its ctlplane anchor `.9+N` appended to the bridge's address list
(bridge interface index resolved by name, never hardcoded). Regenerating
the NNCP would delete previous instances' IPs.

**Ordering constraint:** the first NNCP must claim `NNCP_INTERFACE` before
any node reboot. `crc_attach_default_interface` attaches the NIC with a
DHCP reservation for the ctlplane anchor IP; if the node reboots before the
NNCP owns the NIC, NM DHCP hands it the anchor IP and a default route, and
the OpenShift `ovs-configuration` service (which enslaves the default-route
interface into `br-ex`) captures it — the NNCP then fails with
FailedToConfigure (interface claim + anchor IP conflict). This is why
`cinder-lvm` (whose MachineConfigs reboot the node) runs in the instance
chain after `nncp`, not in `infrastructure`; `mc-rollout` waits for the
rollout right after it.

## Ctlplane Allocation (shared /24, sliced)

All instances share the libvirt default network `192.168.122.0/24` (NAT and
DNS handled by libvirt itself — no host provisioning needed). The slice
table lives under Network Addressing; the per-instance pieces are the node
anchor (`NNCP_CTLPLANE_IP_ADDRESS_SUFFIX`, `.9+N`), the MetalLB pool slice
(`CTLPLANE_METALLB_POOL`, `.(70+10N) … (79+10N)`, DNS VIP = its first IP) and
the EDPM static slice (`.(205+10(N-1)) …`, 10 per instance).

## EDPM Nodes

| Instance | Compute IP | Gateway | Name |
|---|---|---|---|
| Instance N | `192.168.122.(195+10N)+i` | `.1` (libvirt) | `edpm-compute-<10*(N-1)+i>` (10-wide suffix blocks, unique across instances) |

`make edpm` (inside `make instance`) creates the VM: static IP from the
instance config, gateway from the table above, per-instance SSH key; the VM
index derives from `DATAPLANE_COMPUTE_0_NAME`. `make clean-edpm` (inside
`make clean-instance`) deletes it. Bring-your-own RHEL 9.x nodes work if the hostname
matches `DATAPLANE_COMPUTE_0_NAME`.

## Control Plane Pipeline

`make controlplane` renders with kustomize and applies with `oc apply -k`:

- **Base** (`templates/controlplane/`): the cinder-operator LVM/nvme-tcp
  sample chain minus the node-level MachineConfigs (dropped via $patch:
  delete) — galera control plane, `cinderVolumes: lvm-nvme-tcp` (LVM driver
  + nvmet export), `cinderBackup` with the Swift driver. The excluded
  MachineConfigs (loopback `cinder-volumes` VG, nvme-fabrics, multipathd)
  are cluster-scoped and applied once by `make cinder-lvm` (instance chain,
  after `nncp`), so `make controlplane` never re-triggers their node reboot.
  `make mc-rollout` (right after `cinder-lvm`) is the shared waiter for any
  pending MachineConfig rollout — no-op when nothing rolled. The `make controlplane` step still labels
  nodes `openstack.org/cinder-lvm=` (idempotent, gates the VG unit).
- **Per-instance render** (`scripts/gen-instance-kustomization.sh`):
  namespace, cinder target IPs on the instance's storage/tenant networks,
  heat enabled, MetalLB annotations with the **shared-IP pattern** —
  one IP (`<internalapi>.80`) for every HTTP API, dedicated IPs for
  RabbitMQ (`.85`) and rabbitmq-cell1 (`.86`), DNS on the ctlplane pool —
  and the dns service upstream resolvers (`DNS_UPSTREAM_SERVERS`, default
  `192.168.122.1`, the libvirt dnsmasq; overridable for real lab
  resolvers).
- **Service set**: keystone, glance, cinder, neutron, nova, ovn, placement,
  swift, horizon, telemetry, dns, barbican, heat enabled; designate, ironic,
  octavia off

**Shared-host LVM:** all instances' cinder-volume services share the
loopback VG `cinder-volumes`, sized by `CINDER_VG_SIZE` (default 80 GB,
applied at `make cinder-lvm`; on a live node the existing loop file is
reused unless grown manually: truncate bigger + losetup -c + pvresize).
If instances contend for capacity, raise `CINDER_VG_SIZE` or add
per-instance VGs in `templates/cinder-lvm/`.

## Instance Configuration

One file per instance, sourced before every `make` command. Create new
instances by copying [config/rhoso1.example.sh](config/rhoso1.example.sh) —
or [rhoso2.example.sh](config/rhoso2.example.sh) for what differs between
two instances — and following the addressing rules above: VLAN subnets
`172.[16+N].[VLAN]`, ctlplane anchor `.9+N`, pool slice `.(70+10N)-(79+10N)`,
EDPM `.(195+10N)+i` (i = 0..9) / `edpm-compute-<N-1>`.

**Must be unique per instance:** `NAMESPACE`,
`NNCP_CTLPLANE_IP_ADDRESS_SUFFIX`, all `NETWORK_*_ADDRESS_PREFIX`,
`CTLPLANE_METALLB_POOL`, `DATAPLANE_COMPUTE_0_IP` /
`DATAPLANE_COMPUTE_0_NAME`.
**Must be shared across instances:** `NNCP_INTERFACE`, `NNCP_BRIDGE`,
`NETWORK_VLAN_START`, `NNCP_CTLPLANE_IP_ADDRESS_PREFIX` (always
`192.168.122`).

Common defaults (Makefile): `TIMEOUT=90`, `NETWORK_MTU=1500`,
`NNCP_INTERFACE=enp6s0`, `NNCP_BRIDGE=ospbr`, `NETWORK_VLAN_START=20`,
`EDPM_VCPUS=8`, `EDPM_RAM=20`, `EDPM_DISK=70`, `EDPM_TOTAL_NODES=1`,
`EDPM_DNS_SERVER=192.168.122.1`, `DNS_UPSTREAM_SERVERS=192.168.122.1`,
`MC_ROLLOUT_TIMEOUT=1800`, `DATAPLANE_WAIT_TIMEOUT=2h`, CRC install
`CRC_VERSION=2.57.0 / CPUS=32 / MEMORY=65536 / DISK=300`.

**Secrets:** generated — `make controlplane` runs install_yamls
`make input`, which writes random credentials to `install_yamls/.secrets.env`
(one file per checkout, shared across its instances; each `osp-secret` lives
in its own namespace). Delete the file to rotate.
