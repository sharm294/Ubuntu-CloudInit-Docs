#! /usr/bin/env bash

set -xe

VMID="${VMID:-8000}"
STORAGE="${STORAGE:-local-zfs}"

IMG="debian-13-generic-amd64.qcow2"
BASE_URL="https://cloud.debian.org/images/cloud/trixie/latest"
EXPECTED_SHA=$(wget -qO- "$BASE_URL/SHA512SUMS" | awk '/'$IMG'/{print $1}')

download() {
    wget -q "$BASE_URL/$IMG"
}

verify() {
    sha512sum "$IMG" | awk '{print $1}'
}

[ ! -f "$IMG" ] && download

ACTUAL_SHA=$(verify)

if [ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]; then
    rm -f "$IMG"
    download
    ACTUAL_SHA=$(verify)
    if [ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]; then
        echo "File download failed: unexpected SHA sum: $ACTUAL_SHA"
        exit 1
    fi
fi

rm -f debian-13-generic-amd64-resized.qcow2
cp debian-13-generic-amd64.qcow2 debian-13-generic-amd64-resized.qcow2
qemu-img resize debian-13-generic-amd64-resized.qcow2 8G

sudo qm destroy $VMID || true
# Create or restore a virtual machine
# --ostype l26: Linux 2.6 kernel
# --memory 1024: arbitrary value since this VM will be used as a template only
# --balloon 1024: sets a minimum RAM for VM with ballooning enabled in Proxmox
# --agent 1: enables Qwemu Guest Agent
# --bios ovmf: use UEFI
# --machine q35: use Q35 chipset vs older 440FX
# --efidisk0 ...: Using UEFI requires creating an EFI disk
# --cpu host: use same CPU type as host...
# --cores 1: with one core...
# --numa 1: and one socket
# --vga serial0 --serial0 socket: set display to serial
# --net0 virtio,bridge=vmbr0: create default network bridge to Proxmox
sudo qm create $VMID --name "debian-13-template" --ostype l26 \
    --memory 1024 --balloon 1024 \
    --agent 1 \
    --bios ovmf --machine q35 --efidisk0 $STORAGE:0,pre-enrolled-keys=0 \
    --cpu host --cores 1 --numa 1 \
    --vga serial0 --serial0 socket  \
    --net0 virtio,bridge=vmbr0
sudo qm importdisk $VMID debian-13-generic-amd64-resized.qcow2 $STORAGE
# omit discard if not SSD
sudo qm set $VMID --scsihw virtio-scsi-pci --virtio0 $STORAGE:vm-$VMID-disk-1,discard=on
sudo qm set $VMID --boot order=virtio0
sudo qm set $VMID --scsi1 $STORAGE:cloudinit

if [ ! -d "/var/lib/vz/snippets" ]; then
  mkdir -p "/var/lib/vz/snippets"
fi

cat << EOF | sudo tee /var/lib/vz/snippets/debian-13.yaml
#cloud-config
runcmd:
    - apt-get update
    - apt-get install -y qemu-guest-agent
    - reboot
# Taken from https://forum.proxmox.com/threads/combining-custom-cloud-init-with-auto-generated.59008/page-3#post-428772
EOF

sudo qm set $VMID --cicustom "vendor=local:snippets/debian-13.yaml"
sudo qm set $VMID --tags debian-template,debian-13,cloudinit
sudo qm set $VMID --ciuser $USER
sudo qm set $VMID --sshkeys ~/.ssh/authorized_keys
sudo qm set $VMID --ipconfig0 ip=dhcp,ip6=dhcp
sudo qm template $VMID
