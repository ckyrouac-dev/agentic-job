#!/usr/bin/env bash
#
# Integration test: bootc install from-existing-root
#
# Creates a Fedora package-mode VM via libvirt, copies the locally-built bootc
# binary into it, then runs "bootc install from-existing-root" to convert the
# traditional package-based system into a bootc-managed system.
#
# The from-existing-root command snapshots the running filesystem into an OCI
# image using buildah, then installs it via to-existing-root — no pre-built
# container image is pulled.
#
# Prerequisites:
#   - libvirt + qemu-kvm + virt-install installed and running
#   - genisoimage (for cloud-init ISO)
#   - ~/projects/bootc repo with compilable source (or pre-built binary)
#   - ~/password file for sudo (used by CI / local runs)
#   - Fedora Cloud Base qcow2 (auto-downloaded if missing)
#
# Usage: ./tests/bootc-install-from-existing-root-test.sh [--keep]
#   --keep    Keep VM and artifacts after test for debugging
#
# The test validates:
#   1. A package-mode Fedora VM can be created and booted
#   2. The locally-built bootc binary is copied into the VM
#   3. bootc install from-existing-root succeeds (snapshots + installs)
#   4. The VM reboots into a bootc-managed system
#   5. bootc status reports the expected image after conversion
#

set -uo pipefail

# ─── Configuration ───────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

VM_NAME="bootc-from-existing-root-test"
CLOUD_IMAGE_URL="https://dl.fedoraproject.org/pub/fedora/linux/releases/43/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-43-1.6.x86_64.qcow2"
CLOUD_IMAGE_FILE="Fedora-Cloud-Base-Generic-43-1.6.x86_64.qcow2"
IMAGE_REF="localhost/bootc-from-existing-root-test:latest"

BOOTC_REPO="${HOME}/projects/bootc"
BOOTC_BIN=""  # resolved in phase_setup

LIBVIRT_IMAGES="/var/lib/libvirt/images"
WORK_DIR="${LIBVIRT_IMAGES}/${VM_NAME}"
VM_DISK="${WORK_DIR}/disk.qcow2"
CLOUD_INIT_ISO="${WORK_DIR}/cloud-init.iso"
DISK_SIZE="40G"
VM_MEMORY=4096
VM_VCPUS=4

SSH_USER="test"
SSH_PASS="testpass"
SSH_KEY=""
SSH_KEY_PUB=""
SSH_OPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o LogLevel=ERROR"
VM_IP=""

KEEP_VM=false
TIMEOUT_BOOT=180
TIMEOUT_INSTALL=900
TIMEOUT_REBOOT=180

# ─── Test harness ────────────────────────────────────────────────────────────

TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0
CURRENT_TEST=""

pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    echo "  PASS: $CURRENT_TEST"
}

fail() {
    local msg="${1:-}"
    TESTS_FAILED=$((TESTS_FAILED + 1))
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    echo "  FAIL: $CURRENT_TEST${msg:+ — $msg}"
}

run_test() {
    CURRENT_TEST="$1"
    echo "▶ $CURRENT_TEST"
}

summary() {
    echo ""
    echo "═══════════════════════════════════════════════════"
    echo " Results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
    echo "═══════════════════════════════════════════════════"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        return 1
    fi
    return 0
}

# ─── Helpers ─────────────────────────────────────────────────────────────────

_sudo() {
    if [[ -f ~/password ]]; then
        sudo -S "$@" < ~/password 2>/dev/null
    else
        sudo "$@"
    fi
}

log() {
    echo "[$(date '+%H:%M:%S')] $*"
}

die() {
    echo "FATAL: $*" >&2
    cleanup
    exit 1
}

ssh_cmd() {
    ssh ${SSH_OPTS} -i "${SSH_KEY}" "${SSH_USER}@${VM_IP}" "$@"
}

ssh_cmd_root() {
    ssh ${SSH_OPTS} -i "${SSH_KEY}" "root@${VM_IP}" "$@"
}

scp_to_vm() {
    scp ${SSH_OPTS} -i "${SSH_KEY}" "$1" "root@${VM_IP}:$2"
}

wait_for_ssh() {
    local timeout="$1"
    local elapsed=0
    log "Waiting for SSH (timeout: ${timeout}s)..."
    while [[ $elapsed -lt $timeout ]]; do
        if ssh_cmd "true" 2>/dev/null; then
            log "SSH is ready (${elapsed}s)"
            return 0
        fi
        sleep 5
        elapsed=$((elapsed + 5))
    done
    log "SSH timeout after ${timeout}s"
    return 1
}

get_vm_ip() {
    local attempts=0
    local max_attempts=36  # 3 minutes
    while [[ $attempts -lt $max_attempts ]]; do
        VM_IP=$(_sudo virsh domifaddr "${VM_NAME}" 2>/dev/null \
            | grep -oP '(\d{1,3}\.){3}\d{1,3}' | head -1)
        if [[ -n "${VM_IP}" ]]; then
            log "VM IP: ${VM_IP}"
            return 0
        fi
        sleep 5
        attempts=$((attempts + 1))
    done
    log "Failed to get VM IP"
    return 1
}

# ─── Setup / Teardown ───────────────────────────────────────────────────────

build_bootc() {
    # Check for existing binary first
    if [[ -x "${BOOTC_REPO}/target/release/bootc" ]]; then
        BOOTC_BIN="${BOOTC_REPO}/target/release/bootc"
        log "Using existing release binary: ${BOOTC_BIN}"
        return 0
    fi

    if [[ -x "${BOOTC_REPO}/target/debug/bootc" ]]; then
        BOOTC_BIN="${BOOTC_REPO}/target/debug/bootc"
        log "Using existing debug binary: ${BOOTC_BIN}"
        return 0
    fi

    # Build from source
    log "Building bootc from source (release)..."
    (cd "${BOOTC_REPO}" && cargo build --release) \
        || die "Failed to build bootc from ${BOOTC_REPO}"
    BOOTC_BIN="${BOOTC_REPO}/target/release/bootc"
    [[ -x "${BOOTC_BIN}" ]] || die "bootc binary not found after build: ${BOOTC_BIN}"
    log "Built bootc: ${BOOTC_BIN}"
}

generate_ssh_key() {
    SSH_KEY="$(mktemp -t bootc-test-key-XXXXXX)"
    rm -f "${SSH_KEY}"
    ssh-keygen -t ed25519 -f "${SSH_KEY}" -N "" -q
    SSH_KEY_PUB="$(cat "${SSH_KEY}.pub")"
}

create_cloud_init_iso() {
    local ci_dir
    ci_dir="$(mktemp -d)"

    cat > "${ci_dir}/meta-data" <<EOF
instance-id: ${VM_NAME}
local-hostname: ${VM_NAME}
EOF

    cat > "${ci_dir}/user-data" <<EOF
#cloud-config
users:
  - name: ${SSH_USER}
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    lock_passwd: false
    plain_text_passwd: ${SSH_PASS}
    ssh_authorized_keys:
      - ${SSH_KEY_PUB}
  - name: root
    ssh_authorized_keys:
      - ${SSH_KEY_PUB}

ssh_pwauth: true

runcmd:
  - systemctl enable --now sshd
EOF

    genisoimage -output "${CLOUD_INIT_ISO}" \
        -volid cidata -joliet -rock \
        "${ci_dir}/user-data" "${ci_dir}/meta-data" 2>/dev/null

    rm -rf "${ci_dir}"
}

download_cloud_image() {
    local cache_dir="${LIBVIRT_IMAGES}/cache"
    local cached_image="${cache_dir}/${CLOUD_IMAGE_FILE}"

    _sudo mkdir -p "${cache_dir}"

    if _sudo test -f "${cached_image}"; then
        log "Using cached cloud image: ${cached_image}"
    else
        log "Downloading Fedora Cloud image..."
        _sudo curl -fSL -o "${cached_image}" "${CLOUD_IMAGE_URL}" \
            || die "Failed to download cloud image"
        log "Download complete"
    fi

    # Create a working copy with expanded disk
    _sudo qemu-img create -f qcow2 -b "${cached_image}" -F qcow2 "${VM_DISK}" "${DISK_SIZE}" \
        || die "Failed to create disk from backing image"
}

create_vm() {
    log "Creating VM: ${VM_NAME}"

    _sudo virt-install \
        --name "${VM_NAME}" \
        --memory "${VM_MEMORY}" \
        --vcpus "${VM_VCPUS}" \
        --cpu host \
        --import \
        --disk "${VM_DISK}",format=qcow2 \
        --disk "${CLOUD_INIT_ISO}",device=cdrom \
        --os-variant fedora43 \
        --network network=default \
        --graphics none \
        --console pty,target_type=serial \
        --noautoconsole \
        --wait 0 \
        || die "Failed to create VM"

    log "VM created, waiting for IP..."
    get_vm_ip || die "Could not get VM IP address"
}

cleanup() {
    if [[ "${KEEP_VM}" == true ]]; then
        log "Keeping VM and artifacts (--keep specified)"
        log "  VM name: ${VM_NAME}"
        log "  SSH key: ${SSH_KEY}"
        log "  VM IP:   ${VM_IP:-unknown}"
        log "  To connect: ssh ${SSH_OPTS} -i ${SSH_KEY} ${SSH_USER}@${VM_IP:-<ip>}"
        log "  To destroy: sudo virsh destroy ${VM_NAME} && sudo virsh undefine ${VM_NAME} --remove-all-storage"
        return
    fi

    log "Cleaning up..."

    # Destroy and undefine VM
    _sudo virsh destroy "${VM_NAME}" 2>/dev/null || true
    _sudo virsh undefine "${VM_NAME}" --remove-all-storage 2>/dev/null || true

    # Remove work directory
    _sudo rm -rf "${WORK_DIR}" 2>/dev/null || true

    # Remove SSH key
    if [[ -n "${SSH_KEY}" ]]; then
        rm -f "${SSH_KEY}" "${SSH_KEY}.pub" 2>/dev/null || true
    fi
}

# ─── Test phases ─────────────────────────────────────────────────────────────

phase_setup() {
    log "=== Phase: Setup ==="

    # Parse args
    for arg in "$@"; do
        case "$arg" in
            --keep) KEEP_VM=true ;;
        esac
    done

    # Preflight checks
    command -v virsh >/dev/null || die "virsh not found"
    command -v virt-install >/dev/null || die "virt-install not found"
    command -v qemu-img >/dev/null || die "qemu-img not found"
    command -v genisoimage >/dev/null || die "genisoimage not found"

    _sudo virsh net-info default >/dev/null 2>&1 || die "libvirt default network not available"

    # Destroy any leftover VM from a previous run
    _sudo virsh destroy "${VM_NAME}" 2>/dev/null || true
    _sudo virsh undefine "${VM_NAME}" --remove-all-storage 2>/dev/null || true
    _sudo rm -rf "${WORK_DIR}" 2>/dev/null || true

    # Build or locate the bootc binary
    build_bootc

    # Create work directory
    _sudo mkdir -p "${WORK_DIR}"

    generate_ssh_key
    download_cloud_image
    create_cloud_init_iso
}

phase_create_package_vm() {
    log "=== Phase: Create package-mode VM ==="

    run_test "VM creation succeeds"
    create_vm
    pass

    run_test "VM is accessible via SSH"
    if wait_for_ssh "${TIMEOUT_BOOT}"; then
        pass
    else
        fail "SSH not reachable within ${TIMEOUT_BOOT}s"
        die "Cannot proceed without SSH access"
    fi

    run_test "VM is running package-mode Fedora"
    local os_info
    os_info="$(ssh_cmd 'cat /etc/os-release' 2>/dev/null)"
    if echo "${os_info}" | grep -q "Fedora"; then
        pass
    else
        fail "Expected Fedora, got: ${os_info}"
    fi

    run_test "VM is not yet bootc-managed"
    if ssh_cmd_root 'test -d /sysroot/ostree || test -d /ostree/deploy' 2>/dev/null; then
        fail "System already has ostree deployment directories"
    else
        pass
    fi
}

phase_prepare_vm() {
    log "=== Phase: Prepare VM for from-existing-root ==="

    # Install required packages in the VM
    run_test "Install buildah and podman in VM"
    local install_output
    install_output="$(ssh_cmd_root 'dnf install -y buildah podman ostree' 2>&1)"
    local rc=$?
    if [[ $rc -eq 0 ]]; then
        pass
    else
        echo "${install_output}" | tail -5 | sed 's/^/    /'
        fail "Failed to install buildah/podman/ostree (exit code: ${rc})"
        die "Cannot proceed without buildah and podman"
    fi

    # Copy the locally-built bootc binary into the VM
    run_test "Copy bootc binary to VM"
    log "Copying ${BOOTC_BIN} to VM..."
    if scp_to_vm "${BOOTC_BIN}" "/usr/bin/bootc" 2>/dev/null; then
        ssh_cmd_root 'chmod +x /usr/bin/bootc' 2>/dev/null
        pass
    else
        fail "Failed to copy bootc binary to VM"
        die "Cannot proceed without bootc in VM"
    fi

    # Verify bootc is working
    run_test "bootc binary is functional in VM"
    local version_output
    version_output="$(ssh_cmd_root 'bootc --version' 2>&1)"
    if [[ $? -eq 0 ]]; then
        log "bootc version: ${version_output}"
        pass
    else
        fail "bootc --version failed: ${version_output}"
        die "bootc binary not functional"
    fi
}

phase_install_from_existing_root() {
    log "=== Phase: bootc install from-existing-root ==="

    run_test "bootc install from-existing-root succeeds"
    log "Running bootc install from-existing-root --skip-push --image-ref ${IMAGE_REF} ..."
    local install_output
    install_output="$(ssh_cmd_root "bootc install from-existing-root \
        --skip-push \
        --image-ref ${IMAGE_REF} \
        --acknowledge-destructive" 2>&1)"
    local rc=$?
    log "Install output:"
    echo "${install_output}" | sed 's/^/    /'
    if [[ $rc -eq 0 ]]; then
        pass
    else
        fail "bootc install from-existing-root failed (exit code: ${rc})"
        die "Installation failed, cannot proceed"
    fi
}

phase_verify_bootc_system() {
    log "=== Phase: Verify bootc system after reboot ==="

    # Reboot the VM
    run_test "VM reboots successfully"
    log "Rebooting VM..."
    ssh_cmd_root "reboot" 2>/dev/null || true
    sleep 10

    # Wait for the VM to come back
    if wait_for_ssh "${TIMEOUT_REBOOT}"; then
        pass
    else
        fail "VM did not come back after reboot within ${TIMEOUT_REBOOT}s"
        die "Cannot verify post-reboot state"
    fi

    # Verify bootc status
    run_test "System is now bootc-managed"
    local status_output
    status_output="$(ssh_cmd_root 'bootc status' 2>&1)"
    log "bootc status output:"
    echo "${status_output}" | sed 's/^/    /'
    if echo "${status_output}" | grep -q "image"; then
        pass
    else
        fail "bootc status does not show an image"
    fi

    run_test "bootc status reports the snapshot image"
    if echo "${status_output}" | grep -q "bootc-from-existing-root-test"; then
        pass
    else
        fail "Expected image reference containing 'bootc-from-existing-root-test' in bootc status"
    fi

    run_test "System has ostree deployment"
    if ssh_cmd_root 'test -d /sysroot/ostree' 2>/dev/null; then
        pass
    else
        fail "/sysroot/ostree does not exist"
    fi

    run_test "Previous root is accessible at /sysroot"
    if ssh_cmd_root 'test -d /sysroot/root' 2>/dev/null; then
        pass
    else
        # The old root content should be somewhere under /sysroot
        if ssh_cmd_root 'ls /sysroot/' 2>/dev/null | grep -qv ostree; then
            pass
        else
            fail "Previous root filesystem not found under /sysroot"
        fi
    fi
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
    echo "═══════════════════════════════════════════════════"
    echo " bootc install from-existing-root integration test"
    echo "═══════════════════════════════════════════════════"
    echo ""

    trap cleanup EXIT

    phase_setup "$@"
    phase_create_package_vm
    phase_prepare_vm
    phase_install_from_existing_root
    phase_verify_bootc_system

    summary
}

main "$@"
