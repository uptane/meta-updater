OSTREE_BOOTLOADER ?= "systemd-boot"
EFI_PROVIDER:sota = "${@ 'grub-efi' if d.getVar('OSTREE_BOOTLOADER') == 'grub' else 'systemd-boot' }"
PACKAGECONFIG:append:pn-systemd = " ${@ 'efi' if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' else '' }"

# Prepare a flat image directory structure suitable to flash with QDL
IMAGE_CLASSES += "image_types_qcom"
IMAGE_FSTYPES += "ota-esp qcomflash"
IMAGE_TYPEDEP:qcomflash += "ota-ext4 ota-esp"

# Handled by ostree, or set by OSTREE_SEALED_UKI
UKI_CMDLINE = ""
OSTREE_KERNEL_ARGS ?= "console=${KERNEL_CONSOLE} ${OSTREE_KERNEL_ARGS_COMMON} ${KERNEL_CMDLINE_EXTRA}"

# No custom esp image required
QCOM_ESP_IMAGE = ""
QCOM_ESP_FILE = "${IMGDEPLOYDIR}/${IMAGE_LINK_NAME}.ota-esp"
IMAGE_QCOMFLASH_FS_TYPE = "ota-ext4"
# The partition qcomflash writes the ota-ext4 image to, as for non-sota
OSTREE_KERNEL_ARGS_COMMON ?= "root=${QCOM_BOOTIMG_ROOTFS} rootfstype=ext4"

EXTRA_IMAGECMD:ota-esp = "-s 1 -S ${QCOM_VFAT_SECTOR_SIZE}"

UKI_IMAGE_CLASS = "uki"
# No support for UKI on armv7
UKI_IMAGE_CLASS:qcom-armv7a = ""
OSTREE_SEALED_UKI:qcom-armv7a = "0"
IMAGE_CLASSES += "${UKI_IMAGE_CLASS}"
IMAGE_CLASSES:remove:pn-initramfs-ostree-image = "${UKI_IMAGE_CLASS}"

# With multi-dtb the firmware selects the device tree from the FIT image in
# the dtb partition, so do not embed one in the UKI
UKI_DEVICETREE ?= "${@bb.utils.contains('QCOM_DTB_DEFAULT', 'multi-dtb', '', '${KERNEL_DEVICETREE}', d)}"

# Enable OSTree boot counting to generate correct BLS entry filenames (e.g. ostree-2+3.conf)
OSTREE_REPO_CONFIG:append = " sysroot.boot-counting-tries:3"
OSTREE_OTA_REPO_CONFIG:append = " sysroot.boot-counting-tries:3"
