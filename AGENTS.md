# AGENTS.md

Yocto layer providing OTA updates with OSTree and Aktualizr.

It supports GRUB, systemd-boot and U-Boot, UKI deployments, SELinux
build-time labeling and composefs, optionally signed with fs-verity. The
supported Yocto release is whatever `LAYERSERIES_COMPAT_sota` in
`conf/layer.conf` says; `master` builds against the `master` branches of
oe-core, bitbake and meta-openembedded (see `kas/base.yml`).

## Where to look

- `README.adoc`: overview, dependencies, links to the full documentation.
- `CONTRIBUTING.adoc`: branches, DCO and the contributor checklist.
- `classes/`: core logic (`sota.bbclass`, `image_types_ostree.bbclass`, `sota_<platform>.bbclass` for platform support).
- `recipes-*/`: recipes, grouped by area.
- `kas/`: kas configurations for supported machines.
- `lib/oeqa/selftest/cases/`: oe-selftest tests (`updater_*.py`).
- `scripts/`: `run-qemu-ota` (boots images for the selftests), `cfs-enable-fsverity` (see "Composefs") and `ci/` (GitLab CI).

## Build environment

Build inside `kas-container`, which bundles the build environment, so no
build dependencies are installed on the host. You need:

1. `kas-container` on `PATH`, or `KAS_CONTAINER=/abs/path/to/kas-container`
   (from [kas](https://github.com/siemens/kas/blob/master/kas-container)).
2. A container runtime that `kas-container` can use.
3. Work directories outside the repository for build output and shared caches.

`kas-container` uses Docker when it is installed and falls back to Podman
otherwise (set `KAS_CONTAINER_ENGINE` to override), so check the engine it
will pick:

```sh
docker run --rm hello-world    # or, on a Podman-only host: podman run --rm hello-world
```

Do not use `sudo` unless the host setup requires it, and do not create or
modify user groups as part of this workflow.

If `KAS_WORK_DIR`, `KAS_BUILD_DIR`, `DL_DIR` and `SSTATE_DIR` are already set
in the environment, use them as they are. Only set defaults when they are
absent:

```sh
export KAS_WORK_DIR="${KAS_WORK_DIR:-/path/to/kas-work}"   # outside the checkout
export DL_DIR="${DL_DIR:-/path/to/shared-cache/downloads}"
export SSTATE_DIR="${SSTATE_DIR:-/path/to/shared-cache/sstate-cache}"
mkdir -p "${DL_DIR}" "${SSTATE_DIR}" "${KAS_WORK_DIR}"
```

`kas-container` mounts the checkout as `/repo`, `KAS_WORK_DIR` as `/work`,
and `DL_DIR` / `SSTATE_DIR` when set, so the caches persist between builds.
The layer clones (`oe-core`, `bitbake`, `meta-openembedded`, ...) live in
`KAS_WORK_DIR`, and the build directory is `${KAS_WORK_DIR}/build` unless
`KAS_BUILD_DIR` is set. Because `/repo` is the live checkout, do not switch
branches or rebase while a build is running from it.

## Building

| Config                           | Description                                      |
|----------------------------------|--------------------------------------------------|
| `intel-corei7-64.yml`            | Intel x86-64 (EFI, GRUB)                         |
| `intel-corei7-64-cfs.yml`        | Intel x86-64 with composefs                      |
| `intel-corei7-64-cfs-signed.yml` | Intel x86-64 with signed composefs and fs-verity |
| `raspberrypi4-64.yml`            | Raspberry Pi 4 (64-bit)                          |
| `rb3gen2-core-kit.yml`           | Qualcomm RB3 Gen2                                |
| `selinux.yml`                    | SELinux fragment; combine with a machine config  |

`base.yml`, `common-qcom.yml` and `common-rpi.yml` are only included by the
others. Combine fragments with `:`, e.g. `kas/intel-corei7-64.yml:kas/selinux.yml`.

```sh
"${KAS_CONTAINER:-kas-container}" build kas/intel-corei7-64.yml

# Run a command in the build environment, without re-fetching the layers:
"${KAS_CONTAINER:-kas-container}" shell --skip repos_checkout kas/intel-corei7-64.yml \
  -c "bitbake core-image-base"

# Re-run a single task:
"${KAS_CONTAINER:-kas-container}" shell --skip repos_checkout kas/intel-corei7-64.yml \
  -c "bitbake core-image-base -c image_ota_ext4 -f"
```

### Keeping the layers current

kas clones the layers once and does not move existing clones afterwards.
Because `master` follows the upstream `master` branches, a stale
`KAS_WORK_DIR` stops parsing as soon as a versioned bbappend no longer
matches the recipe in the old meta-openembedded clone:

```text
ERROR: No recipes in default available for:
  /build/../repo/recipes-extended/ostree/ostree_2026.4.bbappend
```

After rebasing on upstream `master`, or whenever that error shows up,
refresh the clones with `--update` instead of `--skip repos_checkout`:

```sh
"${KAS_CONTAINER:-kas-container}" shell --update kas/intel-corei7-64.yml \
  -c "bitbake core-image-base"
```

`--update` resets the kas-managed clones to the tip of their branch, so
check that they carry no local work first. When upstream bumps a recipe
that a versioned bbappend tracks, rename the bbappend in the commit that
needs it and check that the carried patches still apply
(`bitbake <recipe> -c patch -f`).

### Disk space

A `core-image-base` build from a cold sstate cache needs on the order of
100 GB in `tmp/`, plus what it adds to `SSTATE_DIR`, and updating the layers
invalidates most of the cache. The kas-generated `local.conf` sets no
`BB_DISKMON_DIRS`, so bitbake runs the disk full instead of stopping. Check
the free space before a build; on a constrained host, add a temporary
`conf/auto.conf` to the build directory (kas does not manage it, so remove it
again afterwards):

```sh
cat > "${KAS_BUILD_DIR:-${KAS_WORK_DIR}/build}/conf/auto.conf" <<'EOF'
INHERIT += "rm_work"
BB_DISKMON_DIRS = "STOPTASKS,${TMPDIR},10G,100K STOPTASKS,${SSTATE_DIR},10G,100K HALT,${TMPDIR},5G,50K"
EOF
```

Never delete build output, sstate or download directories to make room
without asking the user first, even when the content can be regenerated.

## Booting in QEMU

Boot-test changes to OSTree, the image types and the boot flow in QEMU.
`runqemu` needs KVM; `kas-container --kvm` (kas 5.5 or later) passes
`/dev/kvm` into the container and gives the build user access to it:

```sh
"${KAS_CONTAINER:-kas-container}" --kvm shell \
  --skip repos_checkout kas/intel-corei7-64.yml
# then, inside the shell:
runqemu core-image-base wic nographic slirp serial ovmf qemuparams="-m 1024 -no-reboot"
```

Without KVM, or for more control over the machine and the serial log, run
the native QEMU from the build directory on the host. QEMU then falls back
to TCG emulation, which is slower but enough for boot tests; do not run a
build at the same time.

```sh
BUILD_DIR="${KAS_BUILD_DIR:-${KAS_WORK_DIR}/build}"
DEPLOY_DIR="${BUILD_DIR}/tmp/deploy/images/intel-corei7-64"
COMPONENTS="${BUILD_DIR}/tmp/sysroots-components/x86_64"
UNINATIVE="${BUILD_DIR}/tmp/sysroots-uninative/x86_64-linux"
QEMU="${COMPONENTS}/qemu-system-native/usr/bin/qemu-system-x86_64"
LIB_PATH="$(ls -d "${COMPONENTS}"/*/usr/lib | tr '\n' ':')${UNINATIVE}/lib:${UNINATIVE}/usr/lib"

cp "${DEPLOY_DIR}/ovmf.vars.qcow2" /tmp/ovmf.vars.qcow2   # one copy per VM

"${UNINATIVE}/lib/ld-linux-x86-64.so.2" --library-path "${LIB_PATH}" "${QEMU}" \
  -L "${COMPONENTS}/qemu-system-native/usr/share/qemu" \
  -drive if=pflash,format=qcow2,readonly=on,file="${DEPLOY_DIR}/ovmf.code.qcow2" \
  -drive if=pflash,format=qcow2,file=/tmp/ovmf.vars.qcow2 \
  -drive file="${DEPLOY_DIR}/core-image-base-intel-corei7-64.rootfs.wic",format=raw,snapshot=on \
  -cpu IvyBridge -m 1024 -nographic -no-reboot \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
  -chardev file,id=char0,path=/tmp/qemu-serial.log -serial chardev:char0
```

- The native binary cannot be run directly: its ELF interpreter is the
  in-container path `/build/tmp/sysroots-uninative/...`, so the shell reports
  `cannot execute: required file not found`. Run it through the uninative
  loader as above, with libraries from `sysroots-components` (an image's
  `recipe-sysroot-native` is deleted by `rm_work`).
- Intel images need `-cpu IvyBridge` or newer: the kernel is built for
  corei7, and the default `qemu64` CPU fails with invalid opcode faults.
- `snapshot=on` keeps the image in the deploy directory unchanged.

A login prompt alone does not show much. To check the booted system, use
`-serial stdio`, log in as `root` (the kas configs allow an empty password)
and look at `ostree admin status`, `/proc/mounts`,
`systemctl is-system-running` and `journalctl -b -p err`. The image is
BusyBox based: use `head -n N` rather than `head -N`, and there is no
`findmnt`.

## Composefs

`INHERIT += "cfs-support"` boots the OSTree deployment from a composefs
image, and `cfs-signed`, which inherits `cfs-support`, adds ED25519 signed
commits and fs-verity, both enforced at boot. The classes set the
`cfs-support` and `cfs-signed` overrides, which the recipes and image classes
key their changes on (`git grep -E 'cfs-(support|signed)'` lists them all).

The support is ported from
[meta-toradex-torizon](https://github.com/torizon/meta-toradex-torizon)
(`scarthgap-7.x.y`). Keep the two compatible where practical, and record where
further changes come from as described in "Porting from another layer or
project".

The main pieces are:

- `classes/cfs-support.bbclass`, `classes/cfs-signed.bbclass`: the overrides
  and the signing key variables.
- `recipes-extended/ostree/ostree_*.bbappend`: builds ostree with composefs
  (and ed25519 for `cfs-signed`) and installs the target rootfs copy of
  `prepare-root.conf`.
- `recipes-extended/ostree/ostree-prepare-root.inc`: the `prepare-root.conf`
  settings and the function that writes it.
- `recipes-extended/ostree/gen-cfs-keys.inc`: generates the key pair and
  provides `cfs_signed_task_setup()` for the tasks that use it.
- `recipes-core/initrdscripts/initramfs-framework/composefs`: the initramfs
  module, which enables fs-verity on the first boot in the `signed` and
  `verity` modes. Its package also carries the initramfs copy of
  `prepare-root.conf` and, for `cfs-signed`, the public key
  (`/etc/ostree/initramfs-root-binding.key`).
- `recipes-core/initrdscripts/initramfs-framework/machineid`: the initramfs
  module that keeps the machine ID when `/etc` is transient. It stores the
  ID in `/ostree/.machine-id` on the physical root and passes it to systemd
  as the `system.machine_id` credential. Under QEMU, `snapshot=on` discards
  that file, so boot without it to see the ID stay the same.
- `recipes-kernel/linux/composefs.inc`: the kernel configuration fragments.
- `classes/image_types_ostree.bbclass`, `classes/image_types_ota.bbclass`:
  signed commits, the repository configuration and the ext4 `verity` feature.

The variables are documented in `classes/cfs-signed.bbclass` and
`ostree-prepare-root.inc`. The generated key pair is for development only,
and composefs builds make `/etc` transient, so changes to it are lost on
reboot; only the machine ID is kept, by the `machineid` module.

When changing the composefs support:

- Keep `prepare-root.conf` in both the initramfs and the target rootfs.
  ostree reads the deployment's copy when it creates the composefs image at
  deploy time; without it, a signed image fails to boot with
  `Wrong fsverity digest in composefs image`.
- The initramfs ships no kernel modules, so EROFS, OverlayFS and, for
  `cfs-signed`, fs-verity must be built in. `composefs.inc` adds them to
  kernel recipes named `linux-*` that merge `.cfg` fragments from `SRC_URI`;
  other kernels need them in their defconfig.
- `cfs-signed` needs an ext4 root: the initramfs only enables fs-verity on
  ext4, so `ota-btrfs` fails at parse time.
- Keep composefs settings out of the task signatures of other builds: use the
  overrides, or anonymous python as `composefs.inc` and
  `cfs_signed_task_setup()` do. An inline `${@...}` expression is part of the
  signature even when it expands to nothing.
- `/` is an overlay without a backing block device, and systemd's partition
  discovery (ESP automount, `bootctl`) relies on the
  `/run/systemd/volatile-root` link that `ostree-prepare-root` creates since
  ostree 2026.3. Check the ostree version before backporting.

On the first boot in the `signed` or `verity` mode, the initramfs enables
fs-verity on every object in the OSTree repository, which takes several
minutes under QEMU TCG.
With `snapshot=on` that work is discarded, so every boot repeats it.
`scripts/cfs-enable-fsverity` does this on the host instead. It takes an
uncompressed `.wic` or `.ota-ext4` image built with `cfs-signed`, needs root
(for a loop mount), `fsverity-utils`, `e2fsprogs` and a host kernel with
fs-verity, and changes the image in place, so run it on a copy:

```sh
cp --sparse=always "${DEPLOY_DIR}/core-image-base-intel-corei7-64.rootfs.wic" /tmp/cfs-signed.wic
sudo scripts/cfs-enable-fsverity /tmp/cfs-signed.wic
```

For composefs changes, build and boot both `-cfs` and `-cfs-signed`. Boot the
untreated signed image from the deploy directory once to cover the first-boot
path ("Enabling fsverity on the ostree repository" on the console), and use
the treated copy for the other boots. In the booted system, `/proc/mounts`
lists `/` as a `composefs` overlay, with `verity=require` on signed images.

## Testing

- Go through the contributor checklist in `CONTRIBUTING.adoc` before submitting.
- List in the PR description which checks were run and which were not; never claim a check that was not run.

Run the selftests inside `kas-container`:

```sh
"${KAS_CONTAINER:-kas-container}" shell --skip repos_checkout kas/intel-corei7-64.yml \
  -c "oe-selftest -r updater"

# A single module or class:
"${KAS_CONTAINER:-kas-container}" shell --skip repos_checkout kas/intel-corei7-64.yml \
  -c "oe-selftest -r updater_qemux86_64.GeneralTests"
```

The test cases set the `MACHINE` they need (mostly `qemux86-64`) themselves,
so the kas machine config only provides the environment. The GitLab CI
pipeline runs the same tests through the `repo` and Docker based flow in
`scripts/ci/`, not through kas.

## Commits and PRs

- Target `master`; backports go to the release branches.
- Every commit needs `Signed-off-by:` (`git commit -s`).
- AI-assisted commits use `Assisted-by: AGENT_NAME:MODEL_VERSION`, not `Co-Authored-By:`.

### Commit messages

Subjects follow `component: imperative summary`, as in
`ostree: update bbappend to 2026.4` or
`classes/image_types_ota: pull into the OTA sysroot without fsync`. Make each
commit one self-contained change that leaves the tree buildable. Fixups
within a series are not allowed: correct a change in the commit that
introduces it and force-push the branch, after keeping a backup branch.

When committing programmatically, take the `Signed-off-by` identity from the
local git configuration and never make up a name or email:

```text
Signed-off-by: $(git config user.name) <$(git config user.email)>
```

`Assisted-by` goes **before** `Signed-off-by`, so the sign-off is always the
last trailer written by the author. A complete agent-assisted commit
message, at a typical length:

```text
ostree: update bbappend to 2026.4

meta-oe now has ostree v2026.4. The three systemd-boot patches, which
sota_qcom.bbclass selects through OSTREE_BOOTLOADER, still apply in
order on the 2026.4 tarball without fuzz, so no patch changes are
required.

Assisted-by: AGENT_NAME:MODEL_VERSION
Signed-off-by: Author Name <author@example.com>
```

Do not append `Assisted-by` after signing off (for example `git commit -s`
followed by `git interpret-trailers --trailer Assisted-by=...`); write both
trailers in this order in a single commit message.

### Writing for reviewers

Commit messages, code comments and pull request descriptions are read by
maintainers reviewing many changes, so keep them short enough to take in
at a glance. A commit body is usually one or two short paragraphs: the
problem, the change, and any fact the reviewer cannot get from the diff.
Leave out what the diff already shows, the alternatives you considered,
and what the change does not affect, unless a reviewer would otherwise
ask. Get there by saying less, not by compressing it into fragments.

Comment code the way the surrounding file does, and only where the reason
is not obvious; how the code changed belongs in the commit message.

### Porting from another layer or project

When a change comes from existing work (another layer, an upstream project,
a mailing-list patch), record where it came from:

- List every source commit in the body with its abbreviated hash, subject
  and a link to the commit; a link to the repository or branch is not
  enough. Check each hash against a checkout of the source repository
  instead of copying it from a review comment or from memory.
- For a direct port of a single commit, keep the original author
  (`git commit --author=...`) and their `Signed-off-by`, then add a
  bracketed note on the adaptation and your own `Signed-off-by`.
- For a port that combines or adapts several commits, keep your authorship
  and add a `Co-authored-by:` for each original author. These name the
  people who wrote the ported work; agent assistance is recorded with
  `Assisted-by` only.
- Say which parts are specific to the port, so reviewers can tell them from
  the original design.

```text
recipe-name: summary of the change

Explain the problem first, then the change.

Ported from the following <project> commit:

- 0123456789ab ("original subject")
  https://github.com/<org>/<repo>/commit/<full hash>

Signed-off-by: Original Author <original@example.com>
[yourname: adapted to meta-updater]
Signed-off-by: Your Name <you@example.com>
```

Patches carried under `recipes-*/<recipe>/` follow the oe-core rules: each
needs an `Upstream-Status:` tag and the original author's `Signed-off-by`.

### Pull requests

Changes reach `uptane/meta-updater` as GitHub pull requests from a topic
branch in a fork, rebased on the latest upstream `master` (refresh the layer
clones afterwards, see "Keeping the layers current"). Review feedback is
addressed by rewriting the affected commits and force-pushing.

Open a pull request, backports included, only when the user asks for one.
Every pull request lands in the maintainers' review queue, so one the user
did not ask for, or does not know about, is review load nobody wanted.
Otherwise, stop once the change is committed and tell the user it is ready.

### Backports

Fixes land on `master` first and are then backported to the release
branches, such as `wrynose`:

1. Create a topic branch from the release branch, for example
   `backport/<topic>-to-wrynose`.
2. Cherry-pick the original commits with `git cherry-pick -x <sha>`, which
   adds the `(cherry picked from commit <sha>)` line. Keep the original
   subject, body and trailers, and add your own `Signed-off-by` after the
   cherry-pick line if it is not already there.
3. When the user asks for the pull request, open it against the release
   branch and link the original pull request in the description.

A versioned bbappend may need a different name on the release branch,
whose meta-openembedded ships another recipe version than `master`.

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `No recipes in default available for: .../ostree_<version>.bbappend` | Stale layer clones in `KAS_WORK_DIR`, or upstream bumped the recipe | Re-run with `--update`; if upstream moved on, rename the bbappend and check the carried patches |
| `do_patch` fails after a recipe version bump | A carried patch was merged upstream | Check the patch's `Upstream-Status`; if the fix is in the new release, drop the patch instead of refreshing it |
| `OSError: [Errno 28] No space left on device` during a build | No disk monitor in the kas `local.conf` | Ask the user to free space, then resume with `rm_work` and `BB_DISKMON_DIRS` (see "Disk space") |
| `qemu-system-x86_64: cannot execute: required file not found` on the host | The ELF interpreter is the in-container `/build/tmp/...` path | Run QEMU through the uninative loader (see "Booting in QEMU") |
| QEMU "invalid opcode" crash | The default `qemu64` CPU lacks SSE4 | Use `-cpu IvyBridge` |
| `Wrong fsverity digest in composefs image` at boot | `prepare-root.conf` is missing from the target rootfs | Install it from `ostree_*.bbappend` (see "Composefs") |
| `The first line of "<key>.sec" is not a complete ed25519 secret key` | The secret key file is line-wrapped base64 | Convert it with the command in the message, and write new ones with `base64 -w0`, as `gen-cfs-keys.inc` does |
| Build warns that `var/lib` is not preserved | OSTree deployments do not carry `/var`; only `/usr` and `/etc` come from the commit | Move the data under `/usr`, or ignore the warning |
