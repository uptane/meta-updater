OSTREE_BOOTLOADER ?= "grub"
EFI_PROVIDER:sota = "${@ 'grub-efi' if d.getVar('OSTREE_BOOTLOADER') == 'grub' else 'systemd-boot' }"
PACKAGECONFIG:append:sota:pn-systemd = " ${@ 'efi' if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' else '' }"

WKS_FILE:sota = "${@ 'efiimage-sota-xbootldr.wks.in' if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' and bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT')) else 'efiimage-sota.wks.in' }"
IMAGE_BOOT_FILES:sota = ""

IMAGE_FSTYPES:remove:sota = "live hddimg"
OSTREE_KERNEL_ARGS ?= "console=${KERNEL_CONSOLE} ${OSTREE_KERNEL_ARGS_COMMON}"

PREFERRED_RPROVIDER_network-configuration ?= "connman"
IMAGE_INSTALL:append:sota = " network-configuration "
