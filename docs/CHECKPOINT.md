# Checkpoint — multi-OS guests (as of 2026-12-06)

Branch: `master` (`99c78f7` merge + live validation). Plan: `docs/PLAN-multi-os.md`.

## Done
- **Consolidated `master` (`99c78f7`):** Merged `feat/multi-os-m0-m1` + `feat/bsd-guests` + `feat/openbsd-guest` into `origin/master` alongside `bsd-vm.sh` / `lib/{openbsd-install,qemu-sock}.py`. Resolved `.gitignore` and `README.md`, fixed 2 `shellcheck -S warning` issues in `bsd-vm.sh`, closed stacked PRs #2/#3/#4, and pruned `/datanapps/worktrees/win-devvm-openbsd`, `.claude/worktrees/agent-*`, and merged feature branches.
- **Offline tests:** `bash tests/run.sh` passes all suites (`contract.sh`, `guests.sh` for fedora/freebsd/openbsd/ubuntu/windows11, `syntax.sh` across 16 files, and `images.sh`).
- **Live-validated on Linux/libvirt:**
  - `freebsd-dev`: FreeBSD 15.1 (`BASIC-CLOUDINIT` + `nuageinit`), `2560x1440` SPICE/QXL + LightDM/XFCE4, full dev toolchain (`rustc 1.100.1`, `go 1.26.11`, `node 24.22.3`, `clang 19.1.7`, `gcc 14.2.0`), `baseline` checkpoint saved.
  - `openbsd-dev`: OpenBSD 8.0 amd64 (`OpenBSD openbsd.my.domain 8.0 GENERIC.MP#84`), `bill`, `git version 2.55.0`, `doas true`, `baseline` checkpoint saved (stopped).
  - `win11-dev`: Windows 11 Pro unattended install (`Windows11_Client_x64_en-us_26300_9457.iso` + `virtio-win.iso`) + `setup-tools.ps1` (`tools: DONE`): `git version 2.56.1.windows.1`, `rustc 1.100.1`, `Python 3.12.10`, Node `v26.14.0`, `cmake 4.4.4`; graceful `stop` (`shut off`) and `baseline` checkpoint saved.

## NOT verified
- macOS Parallels Desktop regression check on Apple Silicon (`bash 3.2`, `lib/parallels.sh`).
- `bsd-vm.sh` Linux/KVM amd64 path (tested only via `bash -n` and `shellcheck`).

## Next
- Run the macOS Parallels regression check when on Apple Silicon.
