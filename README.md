# Multi-RHOSO

Deploy multiple isolated RHOSO instances on a single OpenShift cluster — up to [5 officially supported](https://docs.redhat.com/en/documentation/red_hat_openstack_services_on_openshift/18.0/html-single/deploying_multiple_rhoso_environments_on_a_single_rhocp_cluster/index). Each instance gets its own namespace, VLAN subnets (`172.[16+N].[VLAN].0/24`), MetalLB IP pools and EDPM compute node. L2 is shared; isolation is per-namespace and per-subnet.

This is a wrapper of [install_yamls](https://github.com/openstack-k8s-operators/install_yamls): the CRC cluster, the shared infrastructure (NMState, MetalLB, cert-manager, OpenStack operators) and, per instance, NetConfig generation, data plane deployment and EDPM VM creation.

## Network Architecture

```
┌─────────────────────────────────────────────────────────────┐
│ OpenShift Cluster (CRC)                                     │
│                                                              │
│  ┌─────────────────┐           ┌─────────────────┐         │
│  │ rhoso1          │           │ rhoso2          │         │
│  │ namespace       │           │ namespace       │         │
│  │                 │           │                 │         │
│  │ Control Plane 1 │           │ Control Plane 2 │         │
│  │ - RabbitMQ      │           │ - RabbitMQ      │         │
│  │ - MariaDB       │           │ - MariaDB       │         │
│  │ - Nova API      │           │ - Nova API      │         │
│  │ - Neutron       │           │ - Neutron       │         │
│  │ - Cinder        │           │ - Cinder        │         │
│  │ ...             │           │ ...             │         │
│  └────────┬────────┘           └────────┬────────┘         │
│           │                             │                   │
│  ┌────────▼────────────────────────────▼────────┐          │
│  │ MetalLB (per-instance namespace pools)       │          │
│  │ - rhoso1 ctlplane: 192.168.122.80-89         │          │
│  │ - rhoso2 ctlplane: 192.168.122.90-99         │          │
│  │ - shared API VIP per instance (.80)          │          │
│  └──────────────────────────────────────────────┘          │
│  ┌──────────────────────────────────────────────┐          │
│  │ NMState (shared VLAN interfaces)             │          │
│  │ - VLAN 20: InternalAPI (172.17/172.18.20)    │          │
│  │ - VLAN 21: Storage (172.17/172.18.21)        │          │
│  │ - VLAN 22: Tenant (172.17/172.18.22)         │          │
│  │ - VLAN 23: StorageMgmt (172.17/172.18.23)    │          │
│  │ - CTLPLANE: shared 192.168.122.0/24, sliced  │          │
│  │   (anchors .10-.14, pods .30-.70 shared,     │          │
│  │    VIP pools .80-.129, EDPMs .205+;          │          │
│  │    libvirt gateway .1)                       │          │
│  └──────────────────────────────────────────────┘          │
└─────────────────────────────────────────────────────────────┘
                     │                    │
                     ▼                    ▼
          ┌──────────────────┐  ┌──────────────────┐
          │ edpm-compute-0   │  │ edpm-compute-1   │
          │ 192.168.122.205  │  │ 192.168.122.215  │
          │ (instance 1's    │  │ (instance 2's    │
          │  EDPM slice)     │  │  EDPM slice)     │
          └──────────────────┘  └──────────────────┘
```


## Prerequisites

- OpenShift with cluster-admin access (existing cluster, or `make openshift`;
  CRC with 32 CPUs / 64 GB RAM / 300 GB disk recommended), `oc` installed.
- Pull secret from
  [console.redhat.com](https://console.redhat.com/openshift/create/local)
  (only for the CRC path).
- One EDPM node per instance: created automatically by `make instance`
  (via `make edpm`: static IP + gateway from the instance config, per-instance
  SSH key). For existing RHEL 9.x servers (hostnames matching
  `DATAPLANE_COMPUTE_0_NAME`), skip VM creation by deploying step-wise —
  `make nncp cinder-lvm mc-rollout namespace netattach metallb-config
  controlplane wait-controlplane dataplane`.

## Quick Start

### 1. Deploy Shared Infrastructure (once)

```bash
make infrastructure   # NMState + MetalLB + cert-manager + OpenStack operators + PVs + cinder host config
```

### 2. Deploy a RHOSO Instance (per instance)

```bash
source config/rhoso1.example.sh && make instance   # EDPM VM, secrets, host discovery
source config/rhoso2.example.sh && make instance   # second instance: own slice, namespace, EDPM VM
```

### 3. Verify

```bash
source config/rhoso1.example.sh && make verify
make verify-nncp                                        # VLAN interfaces and IPs on the CRC node
oc -n rhoso1 rsh openstackclient openstack hypervisor list
```

### 4. Test (optional)

```bash
oc project rhoso1
cd install_yamls/devsetup && make edpm_deploy_instance   # cirros VM + FIP connectivity test
```

### 5. Teardown

```bash
source config/rhoso1.example.sh && make clean-instance   # one instance (NNCP secondary IPs stay: manual)
make clean-infrastructure                # shared operators only (remove instances first)
make clean-all                           # everything: instances, operators and the CRC VM (ground zero)
```

## Configuration

One instance config per session, sourced before every `make` command:
[rhoso1.example.sh](config/rhoso1.example.sh), [rhoso2.example.sh](config/rhoso2.example.sh).

**Must be unique per instance:**
- `NAMESPACE` - instance namespace (`rhoso1`, `rhoso2`, ...)
- `NETWORK_*_ADDRESS_PREFIX` - subnet per VLAN, pattern `172.[16+N].[VLAN]`
  (instance 1: `172.17.X`, instance 2: `172.18.X`, ...)
- `NNCP_CTLPLANE_IP_ADDRESS_SUFFIX` - node anchor (instance N: `.9+N`)
- `CTLPLANE_METALLB_POOL` - VIP pool slice inside the shared
  `192.168.122.0/24` (instance 1: `.80-.89`, instance 2: `.90-.99`, ...)
- `DATAPLANE_COMPUTE_0_IP` and `DATAPLANE_COMPUTE_0_NAME` - EDPM node
  address (inside the instance's `.205+10(N-1)` slice) and its hostname

**Shared across instances (Makefile defaults):**
- `NNCP_CTLPLANE_IP_ADDRESS_PREFIX` (`192.168.122` — one shared
  ctlplane, sliced per instance), `TIMEOUT`, `NETWORK_MTU`,
  `NNCP_INTERFACE`, `NNCP_BRIDGE` (`ospbr`), `NETWORK_VLAN_START`
  (`20`), `DATAPLANE_TOTAL_NODES` (`1`); credentials are generated,
  see the guide

**CRC install:** `CRC_VERSION=2.57.0`, `CPUS=32`, `MEMORY=65536`, `DISK=300`,
`PULL_SECRET=$(HOME)/pull-secret`.

## Documentation

The [Configuration and Implementation Guide](CONFIGURATION.md) covers the
addressing scheme, network architecture and segregation model, NNCP/MetalLB
behavior, the control plane pipeline, per-instance configuration
and host automation.
[gitops/README.md](gitops/README.md) documents the ArgoCD deployment path.
Run `make help` for the command reference.
