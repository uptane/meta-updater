# Netboot initramfs image.
DESCRIPTION = "OSTree initramfs image"

PACKAGE_INSTALL = "initramfs-framework-base \
		   initramfs-module-udev \
		   initramfs-module-rootfs \
		   initramfs-module-ostree \
		   ${VIRTUAL-RUNTIME_base-utils} \
		   udev base-passwd \
		   ${ROOTFS_BOOTSTRAP_INSTALL}"

PACKAGE_INSTALL:append:cfs-support = " \
		   initramfs-module-composefs \
		   initramfs-module-machineid \
"

SYSTEMD_DEFAULT_TARGET = "initrd.target"

IMAGE_NAME_SUFFIX = ""
# Do not pollute the initrd image with rootfs features
IMAGE_FEATURES = ""

# Don't allow the initramfs to contain a kernel
PACKAGE_EXCLUDE = "kernel-image-*"

export IMAGE_BASENAME = "initramfs-ostree-image"
IMAGE_LINGUAS = ""

LICENSE = "MIT"

IMAGE_CLASSES:remove = "image_repo_manifest qemuboot"

IMAGE_FSTYPES = "${INITRAMFS_FSTYPES}"

# Avoid circular dependencies
EXTRA_IMAGEDEPENDS = ""

inherit core-image nopackages

IMAGE_ROOTFS_SIZE = "8192"

# Users will often ask for extra space in their rootfs by setting this
# globally.  Since this is a initramfs, we don't want to make it bigger
IMAGE_ROOTFS_EXTRA_SPACE = "0"
IMAGE_OVERHEAD_FACTOR = "1.0"

BAD_RECOMMENDATIONS += "${VIRTUAL-RUNTIME_base-utils-syslog}"
