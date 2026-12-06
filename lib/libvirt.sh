# shellcheck shell=bash
# libvirt/KVM backend (Linux, rootless qemu:///session). Sourced by provision.sh / vm.sh.
# Implements: hv_check hv_exists hv_destroy hv_create hv_start hv_stop hv_kill hv_state hv_view hv_ssh_dest hv_info
V() { virsh -c "$LIBVIRT_URI" "$@"; }
hv_run() { if [[ -n "${HV_DRYRUN:-}" ]]; then printf '%s\n' "$@"; else "$@"; fi; }   # HV_DRYRUN=1: print argv, don't run

hv_check() {
  local need="virt-install virsh xorriso swtpm qemu-img" f
  if [[ "$IMAGE_KIND" == cloudimg ]]; then
    need="virt-install virsh xorriso qemu-img curl"        # no ISO/virtio media, no TPM
  else
    for f in "$IMAGE_ISO" "$VIRTIO_ISO"; do [[ -r "$f" ]] || { echo "missing: $f" >&2; exit 1; }; done
  fi
  for f in $need; do command -v "$f" >/dev/null || { echo "missing tool: $f" >&2; exit 1; }; done
  [[ -r /dev/kvm && -w /dev/kvm ]] || { echo "/dev/kvm not accessible" >&2; exit 1; }
}

hv_exists() { V dominfo "$VM_NAME" >/dev/null 2>&1; }

hv_destroy() {
  V destroy "$VM_NAME" 2>/dev/null || true
  V undefine "$VM_NAME" --nvram --tpm 2>/dev/null || V undefine "$VM_NAME" --nvram || true
}

# $1 = staged config dir (guest_stage output + authorized_keys)
hv_create() {
  local vi tpm=() disks=() fwd="hostfwd=tcp:127.0.0.1:$SSH_PORT-:22" mode=()
  local gfx="${VM_GRAPHICS:-vnc}" vid="${VM_VIDEO:-virtio}" res_x="${VM_RES_X:-}" res_y="${VM_RES_Y:-}"
  local graphics_arg="vnc,listen=127.0.0.1" video_arg="model.type=$vid" extra_channels=()
  if [[ "$gfx" == spice ]]; then
    graphics_arg="spice,listen=127.0.0.1"
    extra_channels=(--channel "spicevmc,target.type=virtio,target.name=com.redhat.spice.0")
  fi
  if [[ "$vid" == qxl ]]; then
    video_arg="$video_arg,model.ram=65536,model.vram=65536,model.vgamem=65536"
  fi
  if [[ -n "$res_x" && -n "$res_y" ]]; then
    video_arg="$video_arg,xpath0.set=./model/resolution/@x=$res_x,xpath1.set=./model/resolution/@y=$res_y"
  fi
  if [[ "$IMAGE_KIND" == cloudimg ]]; then
    local base
    # shellcheck source=/dev/null
    source "$HERE/lib/images.sh"; source "$HERE/lib/cloudinit.sh"
    base="$(image_fetch "$IMAGE_URL" "$IMAGE_FILE" "$IMAGE_SUMS")" || { echo "image fetch failed" >&2; exit 1; }
    image_overlay "$base" "$VM_DIR/disk.qcow2" "$VM_DISK_GB"
    ci_make_seed "$1" "$VM_DIR/seed.iso"
    mode=(--import)
    disks=(--disk "path=$VM_DIR/disk.qcow2,bus=virtio,cache=none,discard=unmap,boot.order=1"
           --disk "path=$VM_DIR/seed.iso,device=cdrom,bus=sata")
  else
    xorriso -as mkisofs -quiet -J -r -V "$CONFIG_LABEL" -o "$VM_DIR/config.iso" "$1"
    qemu-img create -f qcow2 -o preallocation=off "$VM_DIR/disk.qcow2" "${VM_DISK_GB}G" >/dev/null
    fwd="$fwd,hostfwd=tcp:127.0.0.1:$RDP_PORT-:3389"
    disks=(--disk "path=$VM_DIR/disk.qcow2,bus=virtio,cache=none,discard=unmap,boot.order=1"
           --disk "path=$IMAGE_ISO,device=cdrom,bus=sata,boot.order=2"
           --disk "path=$VIRTIO_ISO,device=cdrom,bus=sata"
           --disk "path=$VM_DIR/config.iso,device=cdrom,bus=sata")
  fi
  vi=("$(command -v virt-install)")
  [[ -x /usr/bin/python3 ]] && vi=(/usr/bin/python3 "${vi[0]}")   # system python (gi bindings), as before
  (( NEED_TPM )) && tpm=(--tpm 'backend.type=emulator,backend.version=2.0,model=tpm-crb')
  hv_run "${vi[@]}" --connect "$LIBVIRT_URI" \
    --name "$VM_NAME" --osinfo "$OS_VARIANT" \
    --memory "$VM_RAM_MB" --vcpus "$VM_VCPUS" --cpu host-passthrough \
    --boot "${UEFI_BOOT:-uefi}" \
    ${MACHINE:+--machine "$MACHINE"} \
    ${tpm[@]+"${tpm[@]}"} \
    ${mode[@]+"${mode[@]}"} \
    "${disks[@]}" \
    --network none \
    --qemu-commandline="-netdev user,id=n0,$fwd -device virtio-net-pci,netdev=n0,mac=$VM_MAC,bus=pcie.0,addr=0x1e" \
    --graphics "$graphics_arg" --video "$video_arg" \
    ${extra_channels[@]+"${extra_channels[@]}"} \
    --channel unix,target.type=virtio,target.name=org.qemu.guest_agent.0 \
    --noautoconsole --wait 0
  # Some installers (Windows: "Press any key to boot from CD") time out; tap BOOT_KEYS for BOOT_KEYS_SECS so unattended boot works.
  if [[ -n "$BOOT_KEYS" && -z "${HV_DRYRUN:-}" ]]; then
    # shellcheck disable=SC2086
    for _ in $(seq 1 "$BOOT_KEYS_SECS"); do V send-key "$VM_NAME" $BOOT_KEYS >/dev/null 2>&1 || true; sleep 1; done
  fi
}

hv_start() { V start "$VM_NAME"; }
hv_stop()  { V shutdown "$VM_NAME"; }
hv_kill()  { V destroy "$VM_NAME"; }
hv_state() { V domstate "$VM_NAME"; }
hv_view()  {
  if [[ "${1:-}" == "--detach" ]]; then
    nohup virt-viewer -c "$LIBVIRT_URI" "$VM_NAME" </dev/null >/dev/null 2>&1 &
    echo "virt-viewer launched (pid $!)"
  else
    exec virt-viewer -c "$LIBVIRT_URI" "$VM_NAME"
  fi
}
hv_ssh_dest() { echo "127.0.0.1 $SSH_PORT"; }   # "<host> <port>"

hv_info() {
  cat <<MSG
  screen   : ./vm.sh view          (virt-viewer) or VNC: $(V domdisplay "$VM_NAME" 2>/dev/null || echo see 'virsh domdisplay')
  ssh      : ./vm.sh ssh           (127.0.0.1:$SSH_PORT -> guest:22)
MSG
  [[ "$IMAGE_KIND" == cloudimg ]] || echo "  rdp      : xfreerdp /v:127.0.0.1:$RDP_PORT /u:$SSH_USER"
}
