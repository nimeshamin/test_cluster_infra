#!/usr/bin/env bash
# Called by New-FcDevVm.ps1 as root in WSL: builds <dir>/<name>.vhdx from the
# Ubuntu cloud image and <dir>/seed.iso with the cloud-init config.
# Usage: prepare-image.sh <dir containing authorized_keys> <vm name>
set -euo pipefail
out=$1 name=$2
base=https://cloud-images.ubuntu.com/noble/current
img=noble-server-cloudimg-amd64.img

if ! command -v qemu-img >/dev/null || ! command -v cloud-localds >/dev/null; then
  apt-get update -qq
  apt-get install -y -qq qemu-utils cloud-image-utils
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl -fL --progress-bar -o "$img" "$base/$img"
curl -fsSL -o SHA256SUMS "$base/SHA256SUMS"
grep " \*\?$img\$" SHA256SUMS | sha256sum -c -

keys=$(sed -e '/^[[:space:]]*$/d' -e 's/\r$//' -e 's/"//g' -e 's/.*/      - "&"/' "$out/authorized_keys")

cat > user-data <<CLOUD
#cloud-config
hostname: $name
users:
  - name: ubuntu
    groups: [sudo, kvm]
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
$keys
package_update: true
packages:
  # Hyper-V guest daemons (reports the VM's IP to the host)
  - linux-cloud-tools-virtual
  # eBPF toolchain; linux-tools provides bpftool and perf
  - linux-tools-virtual
  - linux-headers-virtual
  - clang
  - llvm
  - libbpf-dev
  - bpftrace
  - tcpdump
  - nftables
  # cluster and Firecracker
  - docker.io
  - docker-buildx
  - xfsprogs
  - git
  - make
  - jq
write_files:
  # kind runs out of inotify handles with the default limits
  - path: /etc/sysctl.d/99-kind.conf
    content: |
      fs.inotify.max_user_watches = 524288
      fs.inotify.max_user_instances = 512
runcmd:
  - usermod -aG docker ubuntu
  - snap install go --classic
  - snap install astral-uv --classic
  - curl -fsSL -o /usr/local/bin/kind https://kind.sigs.k8s.io/dl/v0.30.0/kind-linux-amd64
  - curl -fsSL -o /usr/local/bin/kubectl https://dl.k8s.io/release/v1.34.0/bin/linux/amd64/kubectl
  - chmod 0755 /usr/local/bin/kind /usr/local/bin/kubectl
  - su - ubuntu -c 'curl -fsSL https://get.pulumi.com | sh'
power_state:
  mode: reboot
CLOUD
printf 'instance-id: %s\nlocal-hostname: %s\n' "$name" "$name" > meta-data

cloud-localds seed.iso user-data meta-data
qemu-img convert -p -f qcow2 -O vhdx -o subformat=dynamic "$img" disk.vhdx
cp seed.iso "$out/seed.iso"
cp --sparse=never disk.vhdx "$out/$name.vhdx"
