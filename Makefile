# Multi-RHOSO Deployment Makefile
#
# This Makefile orchestrates multi-instance RHOSO (Red Hat OpenStack Services on OpenShift)
# deployments using the upstream install_yamls repository.
#
# Usage:
#   1. Deploy shared infrastructure once:
#      make infrastructure
#
#   2. Deploy first RHOSO instance:
#      source config/rhoso1.example.sh && make instance
#
#   3. Deploy additional instances:
#      source config/rhoso2.example.sh && make instance
#
# Or run individual steps:
#      source config/rhoso1.example.sh && make nncp
#      source config/rhoso1.example.sh && make netattach
#      source config/rhoso1.example.sh && make metallb-config
#      source config/rhoso1.example.sh && make controlplane
#      source config/rhoso1.example.sh && make dataplane
#
# See README.md for detailed documentation.

# Upstream install_yamls directory
INSTALL_YAMLS_DIR := $(CURDIR)/install_yamls

# Shared output directory for both wrapper and upstream
OUT := $(CURDIR)/out
export OUT

# Configuration directory
CONFIG_DIR := $(CURDIR)/config

# Common configuration shared across all RHOSO instances
# These can be overridden by setting environment variables before running make
OPERATOR_NAMESPACE ?= openstack-operators
NNCP_INTERFACE ?= enp6s0
NNCP_BRIDGE ?= ospbr
NETWORK_VLAN_START ?= 20
NETWORK_VLAN_STEP ?= 1
NETWORK_MTU ?= 1500
NNCP_CTLPLANE_IP_ADDRESS_PREFIX ?= 192.168.122
NNCP_DNS_SERVER ?= 192.168.122.1
NNCP_GATEWAY ?= 192.168.122.1
# EDPM VM sizing (used by `make edpm`)
EDPM_CPUS ?= 8
EDPM_RAM ?= 20
EDPM_DISK ?= 70
EDPM_TOTAL_NODES ?= 1
# Shared cinder-volumes loopback VG size (shared across all instances on the
# node; the loop file lives in the CRC VM root filesystem, so keep it within
# the DISK passed to `make openshift`, default 300 GB)
CINDER_VG_SIZE ?= 80G
MC_ROLLOUT_TIMEOUT ?= 1800
DATAPLANE_WAIT_TIMEOUT ?= 2h
# DNS for EDPM firstboot config: libvirt dnsmasq (192.168.122.1) answers
# all subnets on virbr0
EDPM_DNS_SERVER ?= 192.168.122.1
DATAPLANE_SSHD_ALLOWED_RANGES ?= ['192.168.122.0/24']
NETWORK_ISOLATION ?= true
NETWORK_ISOLATION_USE_DEFAULT_NETWORK ?= true
NETWORK_ISOLATION_IPV4 ?= true
NETWORK_ISOLATION_IPV6 ?= false
TIMEOUT ?= 500s

# CRC (OpenShift local cluster) configuration
CRC_VERSION ?= 2.57.0
# OpenShift release used by ensure_openshift_client / ensure_openshift_install
OPENSHIFT_RELEASE ?= 4.20.5
# oc path (ensure_openshift_client installs into ~/bin; keep $PATH order stable
# for ensure_openshift_install's 'oc adm release extract')
OPENSHIFT_CLIENT ?= $(HOME)/bin/oc
PULL_SECRET ?= $(HOME)/pull-secret
CPUS ?= 32
MEMORY ?= 65536
DISK ?= 300

# Export common variables that are shared across all instances
export OPERATOR_NAMESPACE
export NNCP_INTERFACE
export NNCP_BRIDGE
export NETWORK_VLAN_START
export NETWORK_VLAN_STEP
export NETWORK_MTU
export NNCP_CTLPLANE_IP_ADDRESS_PREFIX
export NNCP_DNS_SERVER
export NNCP_GATEWAY
DATAPLANE_TOTAL_NODES = $(EDPM_TOTAL_NODES)
export DATAPLANE_TOTAL_NODES
export DATAPLANE_SSHD_ALLOWED_RANGES
export NETWORK_ISOLATION
export NETWORK_ISOLATION_USE_DEFAULT_NETWORK
export NETWORK_ISOLATION_IPV4
export NETWORK_ISOLATION_IPV6
export TIMEOUT
export CRC_VERSION
export PULL_SECRET
export CPUS
export MEMORY
export DISK

# CRITICAL: Export instance-specific network configuration variables
# These MUST be exported so they pass through to upstream install_yamls Makefile
# These are sourced from config files (rhoso1.example.sh, rhoso2.example.sh, etc.)
export NAMESPACE
export NETWORK_INTERNALAPI_ADDRESS_PREFIX
export NETWORK_STORAGE_ADDRESS_PREFIX
export NETWORK_TENANT_ADDRESS_PREFIX
export NETWORK_STORAGEMGMT_ADDRESS_PREFIX
export NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX
export CTLPLANE_METALLB_POOL
export DATAPLANE_COMPUTE_IP
export DATAPLANE_COMPUTE_0_IP
export DATAPLANE_COMPUTE_0_NAME

# OpenStack operator image configuration
OPENSTACK_K8S_TAG ?= latest
OPENSTACK_IMG ?= quay.io/openstack-k8s-operators/openstack-operator-index:${OPENSTACK_K8S_TAG}

# OpenStack ControlPlane CR sample to use
OPENSTACK_CTLPLANE ?= config/samples/core_v1beta1_openstackcontrolplane_galera_network_isolation.yaml
export OPENSTACK_CTLPLANE

# Upstream repository
INSTALL_YAMLS_REPO := https://github.com/openstack-k8s-operators/install_yamls.git

# Default target - show help when running 'make' without arguments
.DEFAULT_GOAL := help

# Ensure install_yamls exists (clone if missing)
.PHONY: check-install-yamls
check-install-yamls:
	@if [ ! -d "$(INSTALL_YAMLS_DIR)" ]; then \
		echo "========================================"; \
		echo "install_yamls not found - cloning from upstream"; \
		echo "Repository: $(INSTALL_YAMLS_REPO)"; \
		echo "========================================"; \
		git clone $(INSTALL_YAMLS_REPO) $(INSTALL_YAMLS_DIR); \
		echo ""; \
		echo "✅ install_yamls cloned successfully"; \
		echo ""; \
	fi

# Verify NAMESPACE is set (minimal check for all targets)
.PHONY: check-namespace
check-namespace:
	@if [ -z "$(NAMESPACE)" ]; then \
		echo "❌ Error: NAMESPACE not set"; \
		echo ""; \
		echo "Please source a configuration file first:"; \
		echo "  source config/rhoso1.example.sh && make <target>"; \
		echo "  source config/rhoso2.example.sh && make <target>"; \
		exit 1; \
	fi

# Verify NNCP-specific variables
.PHONY: check-nncp-config
check-nncp-config: check-namespace
	@missing=""; \
	if [ -z "$(NETWORK_INTERNALAPI_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_INTERNALAPI_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGE_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGE_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_TENANT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_TENANT_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGEMGMT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGEMGMT_ADDRESS_PREFIX"; fi; \
	if [ -n "$$missing" ]; then \
		echo "❌ Error: Missing required variables for NNCP:"; \
		echo "$$missing" | tr ' ' '\n' | sed 's/^/  - /'; \
		exit 1; \
	fi

# Verify netattach-specific variables
.PHONY: check-netattach-config
check-netattach-config: check-namespace
	@missing=""; \
	if [ -z "$(NETWORK_INTERNALAPI_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_INTERNALAPI_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGE_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGE_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_TENANT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_TENANT_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGEMGMT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGEMGMT_ADDRESS_PREFIX"; fi; \
	if [ -n "$$missing" ]; then \
		echo "❌ Error: Missing required variables for network attachments:"; \
		echo "$$missing" | tr ' ' '\n' | sed 's/^/  - /'; \
		exit 1; \
	fi

# Verify MetalLB-specific variables
.PHONY: check-metallb-config
check-metallb-config: check-namespace
	@missing=""; \
	if [ -z "$(CTLPLANE_METALLB_POOL)" ]; then missing="$$missing CTLPLANE_METALLB_POOL"; fi; \
	if [ -z "$(NETWORK_INTERNALAPI_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_INTERNALAPI_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGE_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGE_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_TENANT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_TENANT_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX"; fi; \
	if [ -n "$$missing" ]; then \
		echo "❌ Error: Missing required variables for MetalLB:"; \
		echo "$$missing" | tr ' ' '\n' | sed 's/^/  - /'; \
		exit 1; \
	fi

# Verify EDPM-specific variables
.PHONY: check-edpm-config
check-edpm-config: check-namespace
	@missing=""; \
	if [ -z "$(DATAPLANE_COMPUTE_IP)" ]; then missing="$$missing DATAPLANE_COMPUTE_IP"; fi; \
	if [ -z "$(DATAPLANE_COMPUTE_0_IP)" ]; then missing="$$missing DATAPLANE_COMPUTE_0_IP"; fi; \
	if [ -z "$(DATAPLANE_COMPUTE_0_NAME)" ]; then missing="$$missing DATAPLANE_COMPUTE_0_NAME"; fi; \
	if [ -n "$$missing" ]; then \
		echo "❌ Error: Missing required variables for EDPM:"; \
		echo "$$missing" | tr ' ' '\n' | sed 's/^/  - /'; \
		exit 1; \
	fi


# Verify EDPM VM creation variables (make edpm)
.PHONY: check-edpm-vm-config
check-edpm-vm-config: check-namespace
	@errors=""; \
	if [ -z "$(DATAPLANE_COMPUTE_0_NAME)" ]; then errors="$$errors DATAPLANE_COMPUTE_0_NAME"; fi; \
	suffix="$${DATAPLANE_COMPUTE_0_NAME#edpm-compute-}"; \
	case "$(DATAPLANE_COMPUTE_0_NAME)" in \
		edpm-compute-*) case "$$suffix" in ''|*[!0-9]*) errors="$$errors DATAPLANE_COMPUTE_0_NAME(suffix after edpm-compute- must be numeric)" ;; esac ;; \
		*) errors="$$errors DATAPLANE_COMPUTE_0_NAME(must match edpm-compute-<index>)" ;; \
	esac; \
	if [ -z "$(DATAPLANE_COMPUTE_0_IP)" ]; then errors="$$errors DATAPLANE_COMPUTE_0_IP"; fi; \
	case "$(DATAPLANE_COMPUTE_0_IP)" in \
		$(NNCP_CTLPLANE_IP_ADDRESS_PREFIX).*) ;; \
		*) errors="$$errors DATAPLANE_COMPUTE_0_IP(must be inside $(NNCP_CTLPLANE_IP_ADDRESS_PREFIX).0/24)" ;; \
	esac; \
	if [ -n "$$errors" ]; then \
		echo "❌ Error: invalid EDPM VM config:$$errors"; \
		echo "Check NNCP_CTLPLANE_IP_ADDRESS_PREFIX, DATAPLANE_COMPUTE_0_NAME and DATAPLANE_COMPUTE_0_IP in your config."; \
		exit 1; \
	fi

# Verify all required variables for full instance deployment
.PHONY: check-instance-config
check-instance-config: check-namespace
	@missing=""; \
	if [ -z "$(NETWORK_INTERNALAPI_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_INTERNALAPI_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGE_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGE_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_TENANT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_TENANT_ADDRESS_PREFIX"; fi; \
	if [ -z "$(NETWORK_STORAGEMGMT_ADDRESS_PREFIX)" ]; then missing="$$missing NETWORK_STORAGEMGMT_ADDRESS_PREFIX"; fi; \
	if [ -z "$(CTLPLANE_METALLB_POOL)" ]; then missing="$$missing CTLPLANE_METALLB_POOL"; fi; \
	if [ -z "$(DATAPLANE_COMPUTE_IP)" ]; then missing="$$missing DATAPLANE_COMPUTE_IP"; fi; \
	if [ -z "$(DATAPLANE_COMPUTE_0_IP)" ]; then missing="$$missing DATAPLANE_COMPUTE_0_IP"; fi; \
	if [ -z "$(DATAPLANE_COMPUTE_0_NAME)" ]; then missing="$$missing DATAPLANE_COMPUTE_0_NAME"; fi; \
	if [ -n "$$missing" ]; then \
		echo "❌ Error: Missing required configuration variables:"; \
		echo "$$missing" | tr ' ' '\n' | sed 's/^/  - /'; \
		echo ""; \
		echo "Please ensure your config file sets all required variables."; \
		echo ""; \
		echo "Example config file (config/rhoso3.example.sh):"; \
		echo "  export NAMESPACE=openstack3"; \
		echo "  export NETWORK_INTERNALAPI_ADDRESS_PREFIX=172.37.0"; \
		echo "  export NETWORK_STORAGE_ADDRESS_PREFIX=172.39.0"; \
		echo "  export NETWORK_TENANT_ADDRESS_PREFIX=172.41.0"; \
		echo "  export NETWORK_STORAGEMGMT_ADDRESS_PREFIX=172.42.0"; \
		echo "  export NNCP_CTLPLANE_IP_ADDRESS_SUFFIX=12"; \
		echo "  export CTLPLANE_METALLB_POOL=192.168.122.100-192.168.122.109"; \
		echo "  export DATAPLANE_COMPUTE_IP=192.168.122.225"; \
		echo "  export DATAPLANE_COMPUTE_0_IP=192.168.122.225"; \
		echo "  export DATAPLANE_COMPUTE_0_NAME=edpm-compute-20"; \
		exit 1; \
	fi
	@echo "✅ Instance configuration validated for namespace: $(NAMESPACE)"
	@echo "  * EDPM nodes:          $(EDPM_TOTAL_NODES) x from $(DATAPLANE_COMPUTE_0_NAME) ($(DATAPLANE_COMPUTE_0_IP))"

# Help target
.PHONY: help
help: ## Show this help message
	@echo ""
	@echo "Multi-RHOSO Deployment"
	@echo ""
	@echo "Setup:"
	@echo "  cp config/rhoso1.example.sh config/rhoso1.local.sh  # then edit and source it"
	@echo ""
	@echo "Usage:"
	@echo "  make <target>"
	@echo ""
	@echo "Targets:"
	@printf "\033[1m1. Deploy (once per cluster)\033[0m\n"
	@printf "  \033[36m%-25s\033[0m %s\n" openshift "Install OpenShift via CRC + dev tools (skip if you have a cluster)"
	@printf "  \033[36m%-25s\033[0m %s\n" infrastructure "Deploy all shared infrastructure (ovn-gateway, nmstate, metallb, certmanager, openstack operators, storage)"
	@printf "\n\033[1m2. Deploy (per instance, after sourcing config)\033[0m\n"
	@printf "  \033[36m%-25s\033[0m %s\n" instance "Deploy complete RHOSO instance"
	@printf "\n\033[1m3. Verify\033[0m\n"
	@printf "  \033[36m%-25s\033[0m %s\n" verify "Verify this instance's deployment (requires config sourced)"
	@printf "\n\033[1m4. Teardown (instance first, then shared)\033[0m\n"
	@printf "  \033[36m%-25s\033[0m %s\n" clean-instance "Remove this instance (NNCP secondary IPs stay: manual)"
	@printf "  \033[36m%-25s\033[0m %s\n" clean-openshift "Remove the OpenShift (CRC) VM and its extra NIC"
	@printf "  \033[36m%-25s\033[0m %s\n" clean-all "Everything: EDPM VMs and the CRC VM (ground zero)"
	@echo ""

###
# OPENSHIFT INSTALLATION
##############################################################################

.PHONY: download_tools
download_tools: check-install-yamls ## Download required development tools (kubectl, kustomize, oc, etc.)
	@echo "=========================================="
	@echo "Downloading Development Tools"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup download_tools

.PHONY: check-var-%
check-var-%:
	@if [ -z "$($(*))" ]; then \
		echo "Error: $* is required but not set"; \
		exit 1; \
	fi
	@if [ "$*" = "PULL_SECRET" ] && [ ! -f "$($(*))" ]; then \
		echo "Error: PULL_SECRET file not found: $($(*))"; \
		echo "Hint: download it from https://console.redhat.com/openshift/create/local"; \
		echo "      or point PULL_SECRET at an existing file (default: ~/pull-secret)"; \
		exit 1; \
	fi

.PHONY: prerequisites
prerequisites: check-install-yamls ## Install basic tools and download install_yamls devsetup tools
	@sudo dnf -y install gcc-c++ zip pciutils squid wget curl python tar yq kustomize ansible openssl
	@$(MAKE) download_tools

.PHONY: ensure_openshift_client
ensure_openshift_client: ## Installs OpenShift Client if it doesn't exist in $PATH
ifeq (,$(shell which oc 2>/dev/null))
	$(info Downloading the OpenShift Client $(OPENSHIFT_RELEASE))
	@mkdir -p $(HOME)/bin
	@wget https://mirror.openshift.com/pub/openshift-v4/clients/ocp/$(OPENSHIFT_RELEASE)/openshift-client-linux.tar.gz || { \
		echo "Error: Failed to download openshift-client-linux.tar.gz" >&2; \
		echo "Be sure to set a valid OPENSHIFT_RELEASE, see https://mirror.openshift.com/pub/openshift-v4/clients/ocp/" >&2; \
		exit 1; \
	}
	@tar -xzf openshift-client-linux.tar.gz -C $(HOME)/bin oc
	@rm -f openshift-client-linux.tar.gz
endif

.PHONY: ensure_openshift_install
ensure_openshift_install: ensure_openshift_client check-var-PULL_SECRET ## Installs OpenShift Installer if it doesn't exist in $PATH
ifeq (,$(shell which openshift-install 2>/dev/null))
	$(info Downloading the OpenShift Installer $(OPENSHIFT_RELEASE))
	@RELEASE_IMAGE=$$(curl -s https://mirror.openshift.com/pub/openshift-v4/x86_64/clients/ocp/$(OPENSHIFT_RELEASE)/release.txt | grep 'Pull From: quay.io' | awk -F ' ' '{print $$3}'); \
	if [ -z "$$RELEASE_IMAGE" ]; then \
		echo "Error: Failed to retrieve RELEASE_IMAGE from OpenShift mirror" >&2; \
		exit 1; \
	fi; \
	$(OPENSHIFT_CLIENT) adm release extract --registry-config "$(PULL_SECRET)" --command=openshift-install --to "$(HOME)/bin/" $$RELEASE_IMAGE
endif

.PHONY: openshift
openshift: check-install-yamls check-var-PULL_SECRET prerequisites ## Install and configure OpenShift (CRC local cluster)
	@$(MAKE) -C $(INSTALL_YAMLS_DIR) secrets
	@echo ""
	@echo "=========================================="
	@echo "Installing OpenShift (CRC)"
	@echo "=========================================="
	@echo "CRC Version: $(CRC_VERSION)"
	@echo "Pull Secret: $(PULL_SECRET)"
	@echo "CPUs: $(CPUS)"
	@echo "Memory: $(MEMORY) MB"
	@echo "Disk: $(DISK) GB"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup crc CRC_VERSION=$(CRC_VERSION) PULL_SECRET="$(realpath $(PULL_SECRET))" CPUS=$(CPUS) MEMORY=$(MEMORY) DISK=$(DISK)
	$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup crc_attach_default_interface

.PHONY: clean-openshift
clean-openshift: check-install-yamls ## Remove OpenShift (CRC): detach the extra NIC and its DHCP reservation, then destroy the VM
	@echo "=========================================="
	@echo "Removing OpenShift (CRC)"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup crc_attach_default_interface_cleanup
	$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup crc_cleanup

##############################################################################
# SHARED INFRASTRUCTURE TARGETS (RUN ONCE)
##############################################################################

.PHONY: infrastructure
infrastructure: check-install-yamls ovn-gateway nmstate metallb certmanager openstack openstack-init storage ## Deploy all shared infrastructure

.PHONY: ovn-gateway
ovn-gateway: ## Configure the OVN-Kubernetes gateway (ipForwarding Global + routingViaHost) for EDPM/VIP routing
	@echo "=========================================="
	@echo "Configuring OVN-Kubernetes gateway"
	@echo "=========================================="
	@if [ "$$(oc get network.operator cluster -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.gatewayConfig.ipForwarding}')" = "Global" ] \
		&& [ "$$(oc get network.operator cluster -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.gatewayConfig.routingViaHost}')" = "true" ]; then \
		echo "Gateway already configured (ipForwarding: Global, routingViaHost: true) - skipping"; \
		exit 0; \
	fi
	@echo "NOTE: ovnkube-node pods roll restart (~2-5 min, brief network interruption)"
	@oc patch network.operator cluster --type=merge \
		-p '{"spec":{"defaultNetwork":{"ovnKubernetesConfig":{"gatewayConfig":{"ipForwarding":"Global","routingViaHost":true}}}}}'
	@oc -n openshift-ovn-kubernetes rollout status ds/ovnkube-node --timeout=900s
	@oc wait clusteroperators/network --for=condition=Available --timeout=900s
	@echo "Gateway configured"

.PHONY: nmstate
nmstate: check-install-yamls ## Install NMState operator (network interface configuration)
	@echo "=========================================="
	@echo "Installing NMState Operator"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) nmstate

.PHONY: metallb
metallb: check-install-yamls ## Install MetalLB operator (LoadBalancer IP allocation)
	@echo "=========================================="
	@echo "Installing MetalLB Operator"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) metallb

.PHONY: certmanager
certmanager: check-install-yamls ## Install Cert Manager operator (certificate management)
	@echo "=========================================="
	@echo "Installing Cert Manager Operator"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) certmanager

.PHONY: openstack
openstack: check-install-yamls ## Install OpenStack operators (skips NNCP, NMState, MetalLB)
	@echo "=========================================="
	@echo "Installing OpenStack Operators"
	@echo "=========================================="
	@echo "This will install:"
	@echo "  - Cert Manager operator (certificate management)"
	@echo "  - OpenStack operators (Nova, Neutron, Cinder, etc.)"
	@echo ""
	@echo "Note: NNCP, NMState, and MetalLB are installed separately"
	@echo "      and will be skipped during OpenStack operator installation"
	@echo "=========================================="
	@# Validate marketplace is ready
	$(MAKE) -C $(INSTALL_YAMLS_DIR) validate_marketplace
	@# Create the openstack-operators namespace
	$(MAKE) -C $(INSTALL_YAMLS_DIR) operator_namespace NAMESPACE=openstack-operators
	@# Generate OpenStack operator OLM files (without running dependencies)
	@cd $(INSTALL_YAMLS_DIR) && \
		NAMESPACE=openstack-operators \
		OPERATOR_NAMESPACE=openstack-operators \
		OPERATOR_NAME=openstack \
		OPERATOR_DIR=$(OUT)/openstack-operators/openstack/op \
		IMAGE=$(OPENSTACK_IMG) \
		bash scripts/gen-olm.sh
	@# Apply the OpenStack operator subscription
	@oc apply -f $(OUT)/openstack-operators/openstack/op

.PHONY: openstack-init
openstack-init: check-install-yamls ## Initialize OpenStack operators
	@echo "=========================================="
	@echo "Initializing OpenStack Operators"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) openstack_init

.PHONY: storage
storage: check-install-yamls ## Create persistent volumes for OpenStack
	@echo "=========================================="
	@echo "Creating Persistent Volumes (30 PVs)"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) crc_storage PV_NUM=30

##############################################################################
# RHOSO INSTANCE DEPLOYMENT (requires config sourced)
##############################################################################

# Shared cinder host-side MachineConfigs (losetup cinder-volumes VG,
# nvme-fabrics, multipathd). Apply ONCE per cluster; `make controlplane`
# does not re-apply these. Changing CINDER_VG_SIZE and re-running only
# takes effect on a fresh node (or after growing the loop file manually).
.PHONY: cinder-lvm
cinder-lvm: check-install-yamls ## Apply the shared cinder MachineConfigs (first instance only, after nncp; CINDER_VG_SIZE defaults to 80G; mc-rollout waits for the reboot)
	@if oc get machineconfig 99-master-cinder-lvm-losetup >/dev/null 2>&1 \
		&& oc get machineconfig 99-master-cinder-enable-multipathd >/dev/null 2>&1 \
		&& oc get machineconfig 99-master-cinder-fix-nvme-ids >/dev/null 2>&1 \
		&& oc get machineconfig 99-master-cinder-load-nvmeof >/dev/null 2>&1; then \
		echo "cinder MachineConfigs already applied - skipping"; \
	else \
		echo "=========================================="; \
		echo "Applying shared cinder MachineConfigs (CINDER_VG_SIZE=$(CINDER_VG_SIZE))"; \
		echo "NOTE: the node reboots once when the MachineConfigs first roll out"; \
		echo "=========================================="; \
		mkdir -p $(OUT)/cinder-lvm && \
		sed "s/VG_GB_SIZE=80G/VG_GB_SIZE=$(CINDER_VG_SIZE)/" \
			$(CURDIR)/templates/cinder-lvm/kustomization.yaml > $(OUT)/cinder-lvm/kustomization.yaml && \
		oc apply -k $(OUT)/cinder-lvm && \
		echo "cinder MachineConfigs applied" || exit 1; \
	fi

.PHONY: mc-rollout
mc-rollout: check-install-yamls ## Wait for any pending MachineConfig rollout (node reboot); no-op when nothing rolled
	@echo "Checking for a pending MachineConfig rollout"
	@# Give the MCO a window to notice newly applied configs and flip the
	@# pool to Updating; when nothing rolled this times out and the
	@# Updated/Ready waits below return immediately.
	@# Short detection window: a genuinely-pending rollout flips the pool
	@# to Updating within ~seconds of applying; if it has not flipped in
	@# 120s nothing is rolling and the Updated/Ready waits below return
	@# immediately (already True).
	@timeout 120s bash -c \
		'until oc get mcp master -o jsonpath="{.status.conditions[?(@.type==\"Updating\")].status}" | grep -q True; do sleep 5; done' || true
	@oc wait mcp/master --for=condition=Updated --timeout=$(MC_ROLLOUT_TIMEOUT)s
	@oc wait node --all --for=condition=Ready --timeout=$(MC_ROLLOUT_TIMEOUT)s
	@echo "MachineConfig rollout complete"

.PHONY: instance
instance: check-install-yamls check-instance-config nncp cinder-lvm mc-rollout namespace netattach metallb-config controlplane wait-controlplane edpm dataplane ## Deploy complete RHOSO instance

.PHONY: nncp
nncp: check-install-yamls check-nncp-config ## Configure NNCP (generates for first instance, adds secondary IPs for others)
	@echo "=========================================="
	@echo "Configuring NNCP for namespace: $(NAMESPACE)"
	@# Check if this is the first RHOSO instance by detecting if NNCP already exists
	@if oc get nncp 2>/dev/null | grep -q .; then \
		echo "NNCP already exists - Adding secondary IPs only"; \
		echo "This is an additional RHOSO instance ($(NAMESPACE))"; \
		bash $(CURDIR)/scripts/add-nncp-secondary-ips.sh; \
	else \
		echo "No NNCP found - Generating NNCP with primary IPs"; \
		echo "This is the first RHOSO instance ($(NAMESPACE))"; \
		bash $(CURDIR)/scripts/gen-nncp.sh $(OUT)/$(NAMESPACE)/nncp/cr/enp6s0-crc.yaml && \
		oc apply -f $(OUT)/$(NAMESPACE)/nncp/cr/enp6s0-crc.yaml && \
		timeout 240s bash -c "while ! (oc wait nncp -l osp/interface=$(NNCP_INTERFACE) --for jsonpath='{.status.conditions[0].reason}'=SuccessfullyConfigured); do sleep 10; done" || \
			{ echo "❌ Error: NNCP generation/apply/verify failed"; exit 1; }; \
	fi
	@echo "=========================================="

.PHONY: namespace
namespace: check-install-yamls check-namespace ## Create namespace
	@echo "=========================================="
	@echo "Creating Namespace: $(NAMESPACE)"
	@echo "=========================================="
	$(MAKE) -C $(INSTALL_YAMLS_DIR) namespace

.PHONY: netattach
netattach: check-install-yamls check-netattach-config ## Create network attachments
	@echo "=========================================="
	@echo "Creating Network Attachments for: $(NAMESPACE)"
	@echo "=========================================="
	bash $(CURDIR)/scripts/gen-netattach.sh $(OUT)/$(NAMESPACE)/netattach/cr && \
	oc apply -f $(OUT)/$(NAMESPACE)/netattach/cr/

.PHONY: metallb-config
metallb-config: check-install-yamls check-metallb-config ## Configure MetalLB IP pools with namespace prefixes
	@echo "=========================================="
	@echo "Configuring MetalLB for: $(NAMESPACE)"
	@echo "CtlPlane Pool: $(CTLPLANE_METALLB_POOL)"
	@echo "=========================================="
	@# Use wrapper's script to create namespace-prefixed pools
	@# This ensures pool names match the annotations (e.g., openstack-internalapi)
	@NAMESPACE=$(NAMESPACE) \
		CTLPLANE_METALLB_POOL=$(CTLPLANE_METALLB_POOL) \
		NETWORK_INTERNALAPI_ADDRESS_PREFIX=$(NETWORK_INTERNALAPI_ADDRESS_PREFIX) \
		NETWORK_STORAGE_ADDRESS_PREFIX=$(NETWORK_STORAGE_ADDRESS_PREFIX) \
		NETWORK_TENANT_ADDRESS_PREFIX=$(NETWORK_TENANT_ADDRESS_PREFIX) \
		NETWORK_STORAGEMGMT_ADDRESS_PREFIX=$(NETWORK_STORAGEMGMT_ADDRESS_PREFIX) \
		NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX=$(NETWORK_DESIGNATE_EXT_ADDRESS_PREFIX) \
		bash $(CURDIR)/scripts/patch-metallb-multi-rhoso.sh

.PHONY: controlplane
controlplane: check-install-yamls check-namespace ## Deploy OpenStack control plane with namespace-prefixed MetalLB pools
	@echo "=========================================="
	@echo "Deploying OpenStack Control Plane"
	@echo "Namespace: $(NAMESPACE)"
	@echo "Network Prefixes:"
	@echo "  InternalAPI: $(NETWORK_INTERNALAPI_ADDRESS_PREFIX).0/24"
	@echo "  Storage: $(NETWORK_STORAGE_ADDRESS_PREFIX).0/24"
	@echo "  Tenant: $(NETWORK_TENANT_ADDRESS_PREFIX).0/24"
	@echo "  StorageMgmt: $(NETWORK_STORAGEMGMT_ADDRESS_PREFIX).0/24"
	@echo "=========================================="
	@echo ""
	@echo "Step 1: Creating secrets (osp-secret)..."
	@# CRITICAL: Create secrets before deploying services
	@cd $(INSTALL_YAMLS_DIR) && $(MAKE) input NAMESPACE=$(NAMESPACE)
	@echo ""
	@echo "Step 2: Preparing all YAML files (NetConfig + OpenStackControlPlane)..."
	@# Call netconfig_deploy_prep ONCE to prepare the NetConfig YAML
	@cd $(INSTALL_YAMLS_DIR) && $(MAKE) netconfig_deploy_prep NAMESPACE=$(NAMESPACE)
	@echo ""
	@echo "Step 3: Patching NetConfig YAML with instance-specific IPs..."
	@NAMESPACE=$(NAMESPACE) \
		OUT=$(OUT) \
		NETWORK_INTERNALAPI_ADDRESS_PREFIX=$(NETWORK_INTERNALAPI_ADDRESS_PREFIX) \
		NETWORK_STORAGE_ADDRESS_PREFIX=$(NETWORK_STORAGE_ADDRESS_PREFIX) \
		NETWORK_TENANT_ADDRESS_PREFIX=$(NETWORK_TENANT_ADDRESS_PREFIX) \
		NETWORK_STORAGEMGMT_ADDRESS_PREFIX=$(NETWORK_STORAGEMGMT_ADDRESS_PREFIX) \
		bash $(CURDIR)/scripts/patch-netconfig-yaml.sh
	@echo ""
	@echo "Step 4: Deploying NetConfig (using patched YAML)..."
	@# Deploy NetConfig directly without calling netconfig_deploy
	@cd $(INSTALL_YAMLS_DIR) && DEPLOY_DIR=$(OUT)/$(NAMESPACE)/infra/cr bash scripts/operator-deploy-resources.sh
	@echo ""
	@echo "Step 5: Labeling nodes for the cinder LVM backend..."
	@oc label node --all openstack.org/cinder-lvm= --overwrite
	@echo ""
	@echo "Step 6: Rendering the control plane (kustomize)..."
	@NAMESPACE=$(NAMESPACE) \
		NNCP_CTLPLANE_IP_ADDRESS_PREFIX=$(NNCP_CTLPLANE_IP_ADDRESS_PREFIX) \
		NETWORK_INTERNALAPI_ADDRESS_PREFIX=$(NETWORK_INTERNALAPI_ADDRESS_PREFIX) \
		NETWORK_STORAGE_ADDRESS_PREFIX=$(NETWORK_STORAGE_ADDRESS_PREFIX) \
		NETWORK_TENANT_ADDRESS_PREFIX=$(NETWORK_TENANT_ADDRESS_PREFIX) \
		OUT=$(OUT) bash $(CURDIR)/scripts/gen-instance-kustomization.sh
	@echo ""
	@echo "Step 7: Deploying OpenStackControlPlane (oc apply -k)..."
	@echo "NOTE: the cinder MachineConfigs reboot the node once (first instance only)"
	@oc apply -k $(OUT)/$(NAMESPACE)/cr-manifests

.PHONY: wait-controlplane
wait-controlplane: check-namespace ## Wait for OpenStackControlPlane to be ready
	@echo "=========================================="
	@echo "Waiting for Control Plane to be Ready"
	@echo "Namespace: $(NAMESPACE)"
	@echo "=========================================="
	@echo "Waiting for OpenStackControlPlane to reach STATUS=True..."
	@timeout=1800; \
	elapsed=0; \
	while [ $$elapsed -lt $$timeout ]; do \
		status=$$(oc get openstackcontrolplane -n $(NAMESPACE) -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown"); \
		message=$$(oc get openstackcontrolplane -n $(NAMESPACE) -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].message}' 2>/dev/null || echo "Waiting..."); \
		if [ "$$status" = "True" ]; then \
			echo "✅ OpenStackControlPlane is Ready: $$message"; \
			break; \
		fi; \
		echo "[$$elapsed/$$timeout] Status: $$status - $$message"; \
		sleep 10; \
		elapsed=$$((elapsed + 10)); \
	done; \
	if [ $$elapsed -ge $$timeout ]; then \
		echo "❌ Timeout waiting for OpenStackControlPlane to be ready"; \
		exit 1; \
	fi

.PHONY: dataplane
dataplane: export KIND=OpenStackDataPlaneNodeSet
dataplane: export EDPM_ANSIBLE_SECRET=dataplane-ansible-ssh-private-key-secret
dataplane: export EDPM_NODE_IP=$(DATAPLANE_COMPUTE_IP)
dataplane: export EDPM_DEPLOY_DIR=$(OUT)/$(NAMESPACE)/dataplane/cr
dataplane: export EDPM_SERVER_ROLE=compute
dataplane: export EDPM_EXTRA_NOVA_CONFIG_FILE=$(OUT)/$(NAMESPACE)/dataplane/cr/25-nova-extra.conf
dataplane: check-install-yamls check-edpm-config ## Deploy data plane compute and wait
	@echo "=========================================="
	@echo "Deploying Data Plane Compute"
	@echo "Namespace: $(NAMESPACE)"
	@echo "Compute Nodes:         $(EDPM_TOTAL_NODES) x from $(DATAPLANE_COMPUTE_0_NAME) ($(DATAPLANE_COMPUTE_0_IP)+)"
	@echo "=========================================="
	@# Generate the dataplane CRs via install_yamls targets. Prep always
	@# generates single-node patches (correct for node 0).
	@cd $(INSTALL_YAMLS_DIR) && DATAPLANE_TOTAL_NODES=1 $(MAKE) edpm_deploy_prep </dev/null
	@cd $(INSTALL_YAMLS_DIR) && $(MAKE) edpm_deploy_generate_keys </dev/null
	@# Apply the dataplane services (same as install_yamls' edpm_deploy)
	@cd $(INSTALL_YAMLS_DIR) && sed -e "s/repo-setup current-podified -b antelope/repo-setup current-podified -b antelope/" devsetup/edpm/services/*.yaml | oc apply -f -
	@# Always patch node 0's hostName: upstream's Helm sample hardcodes
	@# "edpm-compute-0"; when EDPM_VM_SUFFIX is non-zero (rhoso2 = 10),
	@# the CR must match the actual VM hostname or validation fails
	@echo "Inserting hostname patch for $(DATAPLANE_COMPUTE_0_NAME)"
	@sed -e "s/{HOSTNAME}/$(DATAPLANE_COMPUTE_0_NAME)/g" \
		$(CURDIR)/templates/dataplane/hostname-patch.yaml > /tmp/hostname-patch-entry.yaml
	@yq -i '.patches += load("/tmp/hostname-patch-entry.yaml")' \
		$(OUT)/$(NAMESPACE)/dataplane/cr/kustomization.yaml
	@if [ $(EDPM_TOTAL_NODES) -gt 1 ]; then \
		echo "Inserting multi-node patches for $(EDPM_TOTAL_NODES) nodes"; \
		for i in $$(seq 1 $$(($(EDPM_TOTAL_NODES) - 1))); do \
			suffix=$$(( $(EDPM_VM_SUFFIX) + $$i )); \
			ip=$$(echo $(DATAPLANE_COMPUTE_0_IP) | awk -F. -v add=$$i '{print $$1"."$$2"."$$3"."$$4+add}'); \
			sed -e "s/{SUFFIX}/$$suffix/g" -e "s/{IP}/$$ip/g" \
				$(CURDIR)/templates/dataplane/multi-node-patches.yaml > /tmp/multi-node-patch-entry.yaml; \
			yq -i '.patches += load("/tmp/multi-node-patch-entry.yaml")' \
				$(OUT)/$(NAMESPACE)/dataplane/cr/kustomization.yaml; \
		done; \
	fi
	@rm -f /tmp/hostname-patch-entry.yaml /tmp/multi-node-patch-entry.yaml
	@oc kustomize $(OUT)/$(NAMESPACE)/dataplane/cr | oc apply -f -
	@echo ""
	@echo "=========================================="
	@echo "Waiting for Data Plane (timeout: $(DATAPLANE_WAIT_TIMEOUT))"
	@echo "=========================================="
	@echo "Watch the per-step progress in another terminal:"
	@echo "  oc get pods -n $(NAMESPACE) -l app=openstackansibleee"
	@oc wait openstackdataplanenodeset/openstack-edpm-ipam -n $(NAMESPACE) --for=condition=Ready --timeout=$(DATAPLANE_WAIT_TIMEOUT)
	@oc wait openstackdataplanedeployment/edpm-deployment -n $(NAMESPACE) --for=condition=Ready --timeout=$(DATAPLANE_WAIT_TIMEOUT)
	@echo ""
	@echo "=========================================="
	@echo "Running Nova Host Discovery"
	@echo "=========================================="
	@echo "Discovering compute hosts and mapping them to cells..."
	@oc -n $(NAMESPACE) exec nova-cell0-conductor-0 -- nova-manage cell_v2 discover_hosts --verbose || echo "Host discovery failed - run manually if needed"
	@echo ""
	@echo "✅ Data plane deployment complete!"
	@echo "Verify hypervisors with: oc -n $(NAMESPACE) rsh openstackclient openstack hypervisor list"

# EDPM VM index (libvirt VM names must be unique across instances on the
# same host): derived from DATAPLANE_COMPUTE_0_NAME (edpm-compute-<index>)
EDPM_VM_SUFFIX := $(lastword $(subst -, ,$(DATAPLANE_COMPUTE_0_NAME)))

.PHONY: edpm
edpm: check-install-yamls check-edpm-vm-config ## Create this instance's EDPM VM (static IP + gateway from config, per-instance SSH key)
	@echo "=========================================="
	@echo "Creating EDPM VM for: $(NAMESPACE)"
	@echo "VM: $(DATAPLANE_COMPUTE_0_NAME) (index $(EDPM_VM_SUFFIX))"
	@echo "IP: $(DATAPLANE_COMPUTE_0_IP)  GW: $(NNCP_CTLPLANE_IP_ADDRESS_PREFIX).1  DNS: $(EDPM_DNS_SERVER)"
	@echo "=========================================="
	@if virsh -c qemu:///system dominfo "$(DATAPLANE_COMPUTE_0_NAME)" &>/dev/null; then \
		echo "❌ Error: libvirt domain $(DATAPLANE_COMPUTE_0_NAME) already exists"; \
		echo "Run 'source config/$(NAMESPACE).example.sh && make clean-edpm' first, or choose another DATAPLANE_COMPUTE_0_NAME"; \
		exit 1; \
	fi
	@# Call the single-node target once per VM: install_yamls' multi-node
	@# loop (EDPM_TOTAL_NODES>1) ignores EDPM_COMPUTE_SUFFIX (uses INDEX)
	@@# and derives IPs from IP_ADDRESS_SUFFIX (100+i), breaking the sliced
	@# addressing. Calling with EDPM_TOTAL_NODES=1 per node keeps the
	@# target's own path (which respects suffix and IP) and the key
	@# generation inside is idempotent.
	@for i in $$(seq 0 $$(($(EDPM_TOTAL_NODES) - 1))); do \
		suffix=$$(( $(EDPM_VM_SUFFIX) + $$i )); \
		ip=$$(echo $(DATAPLANE_COMPUTE_0_IP) | awk -F. -v add=$$i '{print $$1"."$$2"."$$3"."$$4+add}'); \
		echo "Creating edpm-compute-$$suffix at $$ip"; \
		$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup edpm_compute \
			EDPM_TOTAL_NODES=1 \
			EDPM_COMPUTE_SUFFIX=$$suffix \
			EDPM_COMPUTE_VCPUS=$(EDPM_CPUS) \
			EDPM_COMPUTE_RAM=$(EDPM_RAM) \
			EDPM_COMPUTE_DISK_SIZE=$(EDPM_DISK) \
			IP=$$ip \
			GATEWAY=$(NNCP_CTLPLANE_IP_ADDRESS_PREFIX).1 \
			DATAPLANE_DNS_SERVER=$(EDPM_DNS_SERVER) \
			NAMESPACE=$(NAMESPACE) \
			OUTPUT_DIR=$(CURDIR)/out/$(NAMESPACE)/edpm || exit 1; \
	done
	@# Upstream sets only the short hostname (virt-customize --hostname
	@# <name>); edpm_nodes_validation requires an FQDN. Set it on every
	@# node to match the NetConfig ctlplane dnsDomain and add the
	@# /etc/hosts entry, once each VM is reachable over SSH. Node i is
	@# edpm-compute-<suffix+i> at <prefix>.(100+i), matching what
	@# edpm_compute creates.
	@key=$(CURDIR)/out/$(NAMESPACE)/edpm/ansibleee-ssh-key-id_rsa; \
	for i in $$(seq 0 $$(($(EDPM_TOTAL_NODES) - 1))); do \
		name=edpm-compute-$$(($(EDPM_VM_SUFFIX) + $$i)); \
		ip=$$(echo $(DATAPLANE_COMPUTE_0_IP) | awk -F. -v add=$$i '{print $$1"."$$2"."$$3"."$$4+add}'); \
		echo "Setting FQDN on $$name ($$ip)"; \
		for t in $$(seq 1 60); do \
			ssh -i $$key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
				-o ConnectTimeout=5 root@$$ip true 2>/dev/null && break; \
			sleep 5; \
		done; \
		ssh -i $$key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
			root@$$ip \
			"hostnamectl set-hostname $$name.ctlplane.example.com && \
			{ grep -q '$$name\.' /etc/hosts || \
			echo '$$ip $$name.ctlplane.example.com $$name' >> /etc/hosts; }"; \
	done
	@echo ""
	@echo "✅ $(EDPM_TOTAL_NODES) EDPM VM(s) ready from $(DATAPLANE_COMPUTE_0_IP)"

.PHONY: clean-edpm
clean-edpm: check-edpm-vm-config ## Delete this instance's EDPM VM(s) and the SSH key secret
	@# Same per-node pattern as the edpm target: cleanup once per suffix
	@for i in $$(seq 0 $$(($(EDPM_TOTAL_NODES) - 1))); do \
		suffix=$$(( $(EDPM_VM_SUFFIX) + $$i )); \
		echo "Deleting EDPM VM edpm-compute-$$suffix"; \
		$(MAKE) -C $(INSTALL_YAMLS_DIR)/devsetup edpm_compute_cleanup \
			EDPM_TOTAL_NODES=1 EDPM_COMPUTE_SUFFIX=$$suffix || exit 1; \
	done
	@oc delete secret dataplane-ansible-ssh-private-key-secret -n $(NAMESPACE) --ignore-not-found=true
	@echo "✅ EDPM VM(s) deleted"

.PHONY: clean-dataplane
clean-dataplane: ## Clean/delete the dataplane resources
	@echo "=========================================="
	@echo "Cleaning Data Plane Resources"
	@echo "Namespace: $(NAMESPACE)"
	@echo "=========================================="
	@echo "Deleting OpenStackDataPlaneDeployment resources..."
	@oc delete openstackdataplanedeployment --all -n $(NAMESPACE) --ignore-not-found=true
	@echo "Deleting OpenStackDataPlaneNodeSet resources..."
	@oc delete openstackdataplanenodeset --all -n $(NAMESPACE) --ignore-not-found=true
	@echo "Dataplane cleanup complete!"

##############################################################################
# VERIFICATION TARGETS
##############################################################################

.PHONY: verify-nncp
verify-nncp: ## Verify NNCP configuration and IP addresses
	@echo "=========================================="
	@echo "Verifying NNCP Configuration"
	@echo "=========================================="
	@echo ""
	@echo "NNCP Resources:"
	@oc get nncp
	@echo ""
	@echo "=========================================="
	@echo "IP Addresses on CRC Node"
	@echo "=========================================="
	@echo ""
	@echo "VLAN 20 (InternalAPI - $(NNCP_INTERFACE).20):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).20 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "VLAN 21 (Storage - $(NNCP_INTERFACE).21):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).21 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "VLAN 22 (Tenant - $(NNCP_INTERFACE).22):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).22 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "VLAN 23 (StorageMgmt - $(NNCP_INTERFACE).23):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).23 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "VLAN 25 (Designate - $(NNCP_INTERFACE).25):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).25 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "VLAN 26 (DesignateExt - $(NNCP_INTERFACE).26):"
	@oc -n default debug node/crc -- chroot /host ip addr show $(NNCP_INTERFACE).26 2>/dev/null | grep "inet " || echo "  Failed to get IPs"
	@echo ""
	@echo "=========================================="
	@echo "Summary: All VLAN interfaces checked"
	@echo "=========================================="

.PHONY: verify
verify: check-namespace ## Verify instance deployment (requires config sourced)
	@echo "=========================================="
	@echo "Verifying RHOSO Instance: $(NAMESPACE)"
	@echo "=========================================="
	@echo ""
	@echo "Namespace:"
	@oc get namespace $(NAMESPACE)
	@echo ""
	@echo "OpenStackControlPlane:"
	@oc get openstackcontrolplane -n $(NAMESPACE)
	@echo ""
	@echo "MetalLB Pools:"
	@oc get ipaddresspool -n metallb-system | grep $(NAMESPACE) || echo "No pools found for $(NAMESPACE)"
	@echo ""
	@echo "LoadBalancer Services:"
	@oc get svc -n $(NAMESPACE) -o wide | grep -E "LoadBalancer|NAME" || echo "No LoadBalancer services found"

##############################################################################
# CLEANUP TARGETS
##############################################################################

.PHONY: clean-instance
clean-instance: check-namespace ## Remove this instance (requires config sourced)
	@echo "=========================================="
	@echo "Cleaning RHOSO Instance: $(NAMESPACE)"
	@echo "=========================================="
	@$(MAKE) clean-edpm
	@echo "Deleting namespace..."
	@oc delete namespace $(NAMESPACE) --ignore-not-found=true
	@echo ""
	@echo "Deleting MetalLB IPAddressPools..."
	@oc delete ipaddresspool -n metallb-system $(NAMESPACE)-ctlplane --ignore-not-found=true
	@oc delete ipaddresspool -n metallb-system $(NAMESPACE)-internalapi --ignore-not-found=true
	@oc delete ipaddresspool -n metallb-system $(NAMESPACE)-storage --ignore-not-found=true
	@oc delete ipaddresspool -n metallb-system $(NAMESPACE)-tenant --ignore-not-found=true
	@oc delete ipaddresspool -n metallb-system $(NAMESPACE)-designateext --ignore-not-found=true
	@echo ""
	@echo "Deleting MetalLB L2Advertisements..."
	@oc delete l2advertisement -n metallb-system $(NAMESPACE)-ctlplane --ignore-not-found=true
	@oc delete l2advertisement -n metallb-system $(NAMESPACE)-internalapi --ignore-not-found=true
	@oc delete l2advertisement -n metallb-system $(NAMESPACE)-storage --ignore-not-found=true
	@oc delete l2advertisement -n metallb-system $(NAMESPACE)-tenant --ignore-not-found=true
	@oc delete l2advertisement -n metallb-system $(NAMESPACE)-designateext --ignore-not-found=true
	@echo ""
	@echo "✅ Cleanup complete for $(NAMESPACE)"

.PHONY: clean-infrastructure
clean-infrastructure: ## Remove shared infrastructure operators (NMState, MetalLB, OpenStack)
	@echo "=========================================="
	@echo "Cleaning Shared Infrastructure"
	@echo "WARNING: This will remove NMState, MetalLB, and OpenStack operators!"
	@echo "=========================================="
	@echo "Deleting NMState operator..."
	@oc delete nmstate nmstate -n openshift-nmstate --ignore-not-found=true
	@oc delete subscription kubernetes-nmstate-operator -n openshift-nmstate --ignore-not-found=true
	@oc delete csv -n openshift-nmstate -l operators.coreos.com/kubernetes-nmstate-operator.openshift-nmstate --ignore-not-found=true
	@oc delete operatorgroup -n openshift-nmstate --all --ignore-not-found=true
	@oc delete namespace openshift-nmstate --ignore-not-found=true
	@echo ""
	@echo "Deleting MetalLB operator..."
	@oc delete metallb metallb -n metallb-system --ignore-not-found=true
	@oc delete subscription metallb-operator-sub -n metallb-system --ignore-not-found=true
	@oc delete csv -n metallb-system -l operators.coreos.com/metallb-operator.metallb-system --ignore-not-found=true
	@oc delete operatorgroup -n metallb-system --all --ignore-not-found=true
	@oc delete namespace metallb-system --ignore-not-found=true
	@echo ""
	@echo "Deleting OpenStack operators..."
	@oc delete namespace openstack-operators --ignore-not-found=true
	@oc delete namespace cert-manager --ignore-not-found=true
	@echo ""
	@echo "✅ Infrastructure cleanup complete"

.PHONY: clean-all
clean-all: check-install-yamls ## Remove everything: all EDPM VMs and the OpenShift (CRC) VM (ground zero)
	@echo "=========================================="
	@echo "Cleaning All: EDPM VMs and OpenShift (CRC)"
	@echo "WARNING: This destroys every EDPM VM and the CRC VM!"
	@echo "Press Ctrl+C to cancel, Enter to continue..."
	@read confirm
	@echo ""
	@for dom in $$(virsh -c qemu:///system list --all --name | grep '^edpm-compute-'); do \
		echo "Deleting $$dom"; \
		virsh -c qemu:///system destroy "$$dom" >/dev/null 2>&1 || true; \
		virsh -c qemu:///system undefine "$$dom" --nvram --remove-all-storage >/dev/null 2>&1 || true; \
		rm -f "$(HOME)/.crc/machines/crc/$$dom.qcow2" \
			"$(HOME)/.crc/machines/crc/$$dom-nvme1.qcow2" \
			"$(HOME)/.crc/machines/crc/$$dom-nvme2.qcow2"; \
	done
	$(MAKE) clean-openshift
	@echo ""
	@echo "✅ Ground zero: EDPM VMs and the CRC VM removed"
