DISTROOVERRIDES .= "${@bb.utils.contains('DISTRO_FEATURES', 'sota', ':sota', '', d)}"

# Update client installed into every sota image.
SOTA_CLIENT ??= "aktualizr"
SOTA_CLIENT_PROV ??= "${@'aktualizr-shared-prov' if d.getVar('SOTA_CLIENT') == 'aktualizr' else ''}"
SOTA_DEPLOY_CREDENTIALS ?= "1"
SOTA_SKIP_CRED_WARN ?= "0"
SOTA_HARDWARE_ID ??= "${MACHINE}"

SOTA_PUSH_FSTYPES = "${@'ostreepush garagesign garagecheck' if d.getVar('SOTA_PACKED_CREDENTIALS') else ''}"
SOTA_PUSH_FSTYPES[vardepvalue] = "${SOTA_PUSH_FSTYPES}"

IMAGE_CLASSES += " image_types_ostree image_types_ota image_repo_manifest"
IMAGE_INSTALL:append:sota = " ${SOTA_CLIENT} ${@'aktualizr-info' if d.getVar('SOTA_CLIENT') == 'aktualizr' else ''} ${SOTA_CLIENT_PROV} \
                              ostree os-release ostree-kernel ostree-initramfs \
                              ${@bb.utils.contains('BUILD_OSTREE_REPO_TARBALL', '1', 'zstd', '', d)} \
                              ${@'ostree-devicetrees' if oe.types.boolean('${OSTREE_DEPLOY_DEVICETREE}') else ''} \
                              ${@bb.utils.contains('DISTRO_FEATURES', 'selinux systemd', 'ostree-var-relabel', '', d)}"

IMAGE_FSTYPES += "${@bb.utils.contains('DISTRO_FEATURES', 'sota', 'ota-ext4', ' ', d)}"
IMAGE_FSTYPES += "${@bb.utils.contains('DISTRO_FEATURES', 'sota', '${SOTA_PUSH_FSTYPES}', ' ', d)}"
IMAGE_FSTYPES += "${@bb.utils.contains('BUILD_OSTREE_TARBALL', '1', 'ostree.tar.zst', ' ', d)}"
IMAGE_FSTYPES += "${@bb.utils.contains('BUILD_OSTREE_REPO_TARBALL', '1', 'ostreecommit.tar.zst', ' ', d)}"
IMAGE_FSTYPES += "${@bb.utils.contains('BUILD_OTA_TARBALL', '1', 'ota.tar.xz', ' ', d)}"

WKS_FILE:sota ?= "sdimage-sota.wks"

EXTRA_IMAGEDEPENDS:append:sota = " parted-native mtools-native dosfstools-native"

INITRAMFS_FSTYPES ?= "${@oe.utils.ifelse(d.getVar('OSTREE_BOOTLOADER') == 'u-boot', 'cpio.gz.u-boot', 'cpio.gz')}"

# Please redefine OSTREE_REPO in order to have a persistent OSTree repo
OSTREE_REPO ?= "${DEPLOY_DIR_IMAGE}/ostree_repo"
OSTREE_BRANCHNAME ?= "${SOTA_HARDWARE_ID}"
OSTREE_OSNAME ?= "nodistro"
OSTREE_BOOTLOADER ??= 'u-boot'
# Initial loader.conf timeout for OSTREE_BOOTLOADER = "systemd-boot".
# Accepts seconds (0..4294967293), menu-hidden, menu-force or menu-disabled.
OSTREE_SYSTEMD_BOOT_TIMEOUT ?= ""
OSTREE_BOOT_PARTITION ??= "/boot"
OSTREE_KERNEL ??= "${KERNEL_IMAGETYPE}"
OSTREE_KERNEL_ARGS_COMMON ??= "root=LABEL=otaroot rootfstype=ext4"
OSTREE_KERNEL_ARGS ??= "${OSTREE_KERNEL_ARGS_COMMON}"
# "1": seal OSTREE_KERNEL_ARGS plus ostree=/ostree/root.BOOTID in the UKI
# (IMAGE_CLASSES += "uki"), where Secure Boot covers them; replaces UKI_CMDLINE
OSTREE_SEALED_UKI ??= "0"
# The boot id sealed in the UKI; two deployments cannot share one. It only
# changes when do_uki runs again, not when only the ostree commit is rebuilt.
OSTREE_SEALED_BOOT_ID ??= "${@d.getVar('BUILD_ID') or d.getVar('DATETIME')}"
OSTREE_SEALED_BOOT_ID[vardepsexclude] = "DATETIME"
# "1" with OSTREE_SEALED_UKI: publish the UKIs as systemd-boot type #2 entries
# ordered by file name, without the version fields in their os-release (needs
# UKI_OS_RELEASE in uki.bbclass). A device keeps the mode it was flashed with,
# so build its updates with the same value.
OSTREE_SYSTEMD_BOOT_TYPE2 ??= "0"
OSTREE_DEPLOY_DEVICETREE ??= "0"
OSTREE_DEVICETREE ??= "${KERNEL_DEVICETREE}"
OSTREE_MULTI_DEVICETREE_SUPPORT ??= "0"
OSTREE_SYSROOT_READONLY ??= "0"
# /boot on its own partition; with systemd-boot, XBOOTLDR next to the ESP.
# systemd mounts the ESP read-write; an fstab entry can mount it read-only
OSTREE_SEPARATE_BOOT ??= "0"
OSTREE_REPO_CONFIG ?= ""
OSTREE_OTA_REPO_CONFIG ?= ""
OSTREE_EFI_SIZE ?= "524288"
# With an XBOOTLDR /boot, the ESP and XBOOTLDR get the same fixed size by default
OSTREE_WKS_EFI_SIZE ?= "${@'--fixed-size' if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' and bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT')) else '--size'} ${OSTREE_EFI_SIZE}K"
OSTREE_WKS_XBOOTLDR_SIZE ?= "--fixed-size ${OSTREE_EFI_SIZE}K"
# systemd-boot only: "0" masks systemd-boot-update.service, which would
# replace the ESP's systemd-boot outside OSTree
OSTREE_SYSTEMD_BOOT_UPDATE ??= "0"
# systemd-boot only: "0" masks systemd-boot-random-seed.service and, with
# OSTREE_SEPARATE_BOOT (its default there), makes loader/random-seed read-only
OSTREE_SYSTEMD_BOOT_RANDOM_SEED ??= "${@'0' if bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT')) else '1'}"

INITRAMFS_IMAGE ?= "initramfs-ostree-image"

GARAGE_SIGN_TOOL ?= "garage-sign"
GARAGE_SIGN_REPO ?= "${DEPLOY_DIR_IMAGE}/garage_sign_repo"
GARAGE_SIGN_KEYNAME ?= "garage-key"
GARAGE_TARGET_NAME ?= "${OSTREE_BRANCHNAME}"
GARAGE_TARGET_VERSION ?= ""
GARAGE_TARGET_URL ?= ""
GARAGE_TARGET_EXPIRES ?= ""
GARAGE_TARGET_EXPIRE_AFTER ?= ""
GARAGE_CUSTOMIZE_TARGET ?= ""

SOTA_MACHINE ??= "none"
SOTA_MACHINE:rpi ?= "raspberrypi"
SOTA_MACHINE:qcom ?= "qcom"
SOTA_MACHINE:porter ?= "porter"
SOTA_MACHINE:m3ulcb = "m3ulcb"
SOTA_MACHINE:intel-corei7-64 ?= "intel"
SOTA_MACHINE:qemux86-64 ?= "qemux86-64"
SOTA_MACHINE:am335x-evm ?= "am335x-evm-wifi"
SOTA_MACHINE:freedom-u540 ?= "freedom-u540"

SOTA_OVERRIDES_BLACKLIST = "ostree ota"
SOTA_REQUIRED_VARIABLES = "OSTREE_REPO OSTREE_BRANCHNAME OSTREE_OSNAME OSTREE_BOOTLOADER OSTREE_BOOT_PARTITION GARAGE_SIGN_REPO GARAGE_TARGET_NAME"

# Postinst script in fontcache class will create cache
# at this path during do_rootfs
FONTCONFIG_CACHE_DIR:sota = "${libdir}/fontconfig/cache"

inherit sota_sanity sota_${SOTA_MACHINE}

# required by ostree-kernel-initramfs
kernel_do_deploy:append() {
    install -m 0644 ${STAGING_KERNEL_BUILDDIR}/kernel-abiversion $deployDir
}
