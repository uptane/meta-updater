require conf/image-uefi.conf

OTA_SYSROOT = "${WORKDIR}/ota-sysroot"
OTA_BOOT = "${WORKDIR}/ota-boot"
# ESP content when systemd-boot boots from an XBOOTLDR /boot (OSTREE_SEPARATE_BOOT)
OTA_EFI = "${WORKDIR}/ota-efi"
PSEUDO_INCLUDE_PATHS .= ",${OTA_SYSROOT},${OTA_BOOT},${OTA_EFI}"
TAR_IMAGE_ROOTFS:task-image-ota = "${OTA_SYSROOT}"

# Enable composefs and fsverity on the deployed ostree repo; setting
# "ex-integrity.fsverity" to "maybe" rather than "true" is important here
# because it allows the build to succeed on a host not having fsverity support
# while causing ostree to enable fsverity upon deployments on the device.
OSTREE_OTA_REPO_CONFIG:append:cfs-support = " ex-integrity.composefs:true"
OSTREE_OTA_REPO_CONFIG:append:cfs-signed = " ex-integrity.fsverity:maybe"
# Not from anonymous python: image.bbclass expands IMAGE_CMD before that runs
OSTREE_OTA_REPO_CONFIG:append = "${@' sysroot.sd-boot-type2:true' if d.getVar('OSTREE_SEALED_UKI') == '1' and d.getVar('OSTREE_SYSTEMD_BOOT_TYPE2') == '1' else ''}"

# The composefs initramfs module only enables fs-verity on an ext4 root, so a
# signed composefs image on btrfs would not boot.
python() {
    if 'cfs-signed' in (d.getVar('OVERRIDES') or '').split(':') and \
            'ota-btrfs' in (d.getVar('IMAGE_FSTYPES') or '').split():
        bb.fatal("ota-btrfs is not supported with cfs-signed: the composefs "
                 "initramfs module only enables fs-verity on ext4")
}

# ota-esp packs ota-boot, which holds the XBOOTLDR content and no bootloader
# when /boot is on XBOOTLDR
python() {
    if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' and \
            bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT')) and \
            any(t.split('.')[0] == 'ota-esp' for t in (d.getVar('IMAGE_FSTYPES') or '').split()):
        bb.fatal("ota-esp is not supported with OSTREE_SEPARATE_BOOT and "
                 "systemd-boot: it would hold no bootloader")
}

python() {
    import re

    if d.getVar('OSTREE_BOOTLOADER') != 'systemd-boot':
        return

    timeout = d.getVar('OSTREE_SYSTEMD_BOOT_TIMEOUT') or ''
    if timeout in ('', 'menu-hidden', 'menu-force', 'menu-disabled'):
        return

    # UINT32_MAX - 1 and UINT32_MAX are reserved by systemd-boot.
    if re.fullmatch(r'[0-9]+', timeout) and int(timeout) <= 4294967293:
        return

    bb.fatal('OSTREE_SYSTEMD_BOOT_TIMEOUT must be empty, an integer from '
             '0 to 4294967293, menu-hidden, menu-force or menu-disabled')
}

IMAGE_TYPEDEP:ota = "ostreecommit"
do_image_ota[dirs] = "${OTA_SYSROOT} ${OTA_BOOT} ${OTA_EFI}"
do_image_ota[cleandirs] = "${OTA_SYSROOT} ${OTA_BOOT} ${OTA_EFI}"
do_image_ota[depends] = "${@'grub:do_populate_sysroot' if d.getVar('OSTREE_BOOTLOADER') == 'grub' else ''} \
                         ${@'systemd-boot:do_deploy' if d.getVar('OSTREE_BOOTLOADER') == 'systemd-boot' else ''} \
                         ${@'virtual/bootloader:do_deploy' if d.getVar('OSTREE_BOOTLOADER') == 'u-boot' else ''}"
WICVARS:append = " OTA_BOOT OTA_EFI OSTREE_SYSTEMD_BOOT_TIMEOUT OSTREE_SEPARATE_BOOT OSTREE_SYSTEMD_BOOT_RANDOM_SEED \
                    OSTREE_SEALED_UKI OSTREE_SYSTEMD_BOOT_TYPE2"
do_image_wic[depends] += "${@'%s:do_image_ota' % d.getVar('PN') if oe.types.boolean(d.getVar('OSTREE_SEPARATE_BOOT')) else ''}"
IMAGE_CMD:ota () {
	ostree admin --sysroot=${OTA_SYSROOT} init-fs --modern ${OTA_SYSROOT}
	ostree admin --sysroot=${OTA_SYSROOT} os-init ${OSTREE_OSNAME}

	# Preparation required to steer ostree bootloader detection
	mkdir -p ${OTA_SYSROOT}/boot/loader.0
	ln -s loader.0 ${OTA_SYSROOT}/boot/loader

	if [ "${OSTREE_BOOTLOADER}" = "grub" ]; then
		# Used by ostree-grub-generator called by the ostree binary
		export OSTREE_BOOT_PARTITION=${OSTREE_BOOT_PARTITION}

		mkdir -p ${OTA_SYSROOT}/boot/grub2
		ln -s ../loader/grub.cfg ${OTA_SYSROOT}/boot/grub2/grub.cfg
	elif [ "${OSTREE_BOOTLOADER}" = "systemd-boot" ]; then
		if [ -n "${OSTREE_SYSTEMD_BOOT_TIMEOUT}" ]; then
			printf 'timeout %s\n' "${OSTREE_SYSTEMD_BOOT_TIMEOUT}" > ${OTA_SYSROOT}/boot/loader/loader.conf
		else
			touch ${OTA_SYSROOT}/boot/loader/loader.conf
		fi
	elif [ "${OSTREE_BOOTLOADER}" = "u-boot" ]; then
		touch ${OTA_SYSROOT}/boot/loader/uEnv.txt
	elif [ "${OSTREE_BOOTLOADER}" = "syslinux" ]; then
		mkdir -p ${OTA_SYSROOT}/boot/syslinux
		touch ${OTA_SYSROOT}/boot/loader/syslinux.cfg
		ln -s ../loader/syslinux.cfg ${OTA_SYSROOT}/boot/syslinux/syslinux.cfg
	elif [ "${OSTREE_BOOTLOADER}" = "none" ]; then
		ostree config --repo=${OTA_SYSROOT}/ostree/repo set sysroot.bootloader none
	else
		bbfatal "Invalid bootloader: ${OSTREE_BOOTLOADER}"
	fi

	# Apply generic configurations to the deployed repository; they are
	# specified as a series of "key:value ..." pairs.
	for cfg in ${OSTREE_OTA_REPO_CONFIG}; do
		ostree config --repo=${OTA_SYSROOT}/ostree/repo set \
		       "$(echo "${cfg}" | cut -d ":" -f1)" \
		       "$(echo "${cfg}" | cut -d ":" -f2-)"
	done

	ostree_target_hash=$(cat ${WORKDIR}/ostree_manifest)

	# Use OSTree hash to avoid any potential race conditions between
	# multiple builds accessing the same ${OSTREE_REPO}.
	ostree --repo=${OTA_SYSROOT}/ostree/repo pull-local --disable-fsync --remote=${OSTREE_OSNAME} ${OSTREE_REPO} ${ostree_target_hash}
	# A sealed UKI carries the kernel arguments itself.
	kargs_list=""
	if [ "${OSTREE_SEALED_UKI}" != "1" ]; then
		for arg in $(printf '%s' "${OSTREE_KERNEL_ARGS}"); do
			kargs_list="${kargs_list} --karg-append=${arg}"
		done
	fi

	# Create the same reference on the device we use in the archive OSTree
	# repo in ${OSTREE_REPO}. This reference will show up when showing the
	# deployment on the device:
	# ostree admin status
	# If a remote with the name ${OSTREE_OSNAME} is configured, this also
	# will allow to use:
	# ostree admin upgrade
	ostree --repo=${OTA_SYSROOT}/ostree/repo refs --create=${OSTREE_OSNAME}:${OSTREE_BRANCHNAME} ${ostree_target_hash}
	ostree admin --sysroot=${OTA_SYSROOT} deploy ${kargs_list} --os=${OSTREE_OSNAME} ${OSTREE_OSNAME}:${OSTREE_BRANCHNAME}

	if [ ${@ oe.types.boolean('${OSTREE_SYSROOT_READONLY}')} = True ]; then
		ostree config --repo=${OTA_SYSROOT}/ostree/repo set sysroot.readonly true
	fi

	cp -a ${IMAGE_ROOTFS}/var/sota ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/ || true
	# Create /var/sota if it doesn't exist yet
	mkdir -p ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/sota
	# Ensure the permissions are correctly set
	chmod 700 ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/sota

	cp -a ${IMAGE_ROOTFS}/var/local ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/ || true

	mkdir -p ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/rootdirs
	cp -a ${IMAGE_ROOTFS}/home ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/rootdirs/home || true

	# Ensure that /var/local exists (AGL symlinks /usr/local to /var/local)
	install -d ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/local
	# Set package version for the first deployment
	target_version=${ostree_target_hash}
	if [ -n "${GARAGE_TARGET_VERSION}" ]; then
		target_version=${GARAGE_TARGET_VERSION}
	elif [ -e "${STAGING_DATADIR_NATIVE}/target_version" ]; then
		target_version=$(cat "${STAGING_DATADIR_NATIVE}/target_version")
	fi
	mkdir -p ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/sota/import
	echo "{\"${ostree_target_hash}\":\"${GARAGE_TARGET_NAME}-${target_version}\"}" > ${OTA_SYSROOT}/ostree/deploy/${OSTREE_OSNAME}/var/sota/import/installed_versions

	# systemd-boot requires boot content to be available in the vfat/ESP, without link support
	if [ "${OSTREE_BOOTLOADER}" = "systemd-boot" ]; then
		loader=`readlink ${OTA_SYSROOT}/boot/loader`
		rm -f ${OTA_SYSROOT}/boot/boot ${OTA_SYSROOT}/boot/loader
		mv ${OTA_SYSROOT}/boot/${loader} ${OTA_SYSROOT}/boot/loader
		echo -n ${loader} > ${OTA_SYSROOT}/boot/loader/ostree_bootversion

		# separate boot as it will be consumed by wic later
		# copy as ostree deploys with hard link by default
		cp -rf ${OTA_SYSROOT}/boot ${OTA_BOOT}
		# keep an empty boot folder in sysroot as the boot partition's mount point
		rm -rf ${OTA_SYSROOT}/boot
		mkdir -p ${OTA_SYSROOT}/boot

		# systemd-boot EFI for wic: in ota-boot, or with OSTREE_SEPARATE_BOOT,
		# where ota-boot is XBOOTLDR, in the ESP's content in ota-efi
		efi_root=${OTA_BOOT}
		if [ ${@ bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT'))} = True ]; then
			efi_root=${OTA_EFI}
		fi
		# the deployed copy is the one wic puts on the ESP
		install -D ${DEPLOY_DIR_IMAGE}/systemd-boot${EFI_ARCH}.efi $efi_root/boot/${EFIDIR}/${EFI_BOOT_IMAGE}
	fi

	# /boot on its own partition, built from ${OTA_BOOT} (systemd-boot is
	# handled above): keep the empty directory in the sysroot as its mount
	# point. OSTree's "boot -> ." symlink resolves the /boot prefix of the
	# bootloader config paths at the partition root.
	if [ "${OSTREE_BOOTLOADER}" != "systemd-boot" ] && [ ${@ oe.types.boolean('${OSTREE_SEPARATE_BOOT}')} = True ]; then
		cp -a ${OTA_SYSROOT}/boot/. ${OTA_BOOT}/
		find ${OTA_SYSROOT}/boot -mindepth 1 -maxdepth 1 -exec rm -rf {} +
	fi
}

# Adapted from oe_mkext234fs in image_types.bbclass
oe_mkotaespfs() {
	fstype="$1"
	extra_imagecmd=""

	if [ $# -gt 1 ]; then
		shift
		extra_imagecmd=$@
	fi

	# Create a sparse image block.
	bbdebug 1 Executing "dd if=/dev/zero of=${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype seek=${OSTREE_EFI_SIZE} count=0 bs=1024"
	dd if=/dev/zero of=${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype seek=${OSTREE_EFI_SIZE} count=0 bs=1024
	bbdebug 1 "Actual ESP size: `du -s ${OTA_BOOT}`"
	bbdebug 1 "Actual Partition size: `stat -c '%s' ${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype`"
	bbdebug 1 Executing "mkfs.vfat -F 32 -I $extra_imagecmd ${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype"
	mkfs.vfat -F 32 -I $extra_imagecmd ${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype
	mcopy -i ${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype -s ${OTA_BOOT}/boot/* ::/
	# Error codes 0-3 indicate successfull operation of fsck (no errors or errors corrected)
	fsck.vfat -pvfV ${IMGDEPLOYDIR}/${IMAGE_NAME}.$fstype
}
do_image_ota_esp[depends] += "dosfstools-native:do_populate_sysroot mtools-native:do_populate_sysroot"
IMAGE_TYPEDEP:ota-esp = "ota"
IMAGE_TYPES += "ota-esp"
EXTRA_IMAGECMD:ota-esp ?= ""
IMAGE_CMD:ota-esp = "oe_mkotaespfs ota-esp ${EXTRA_IMAGECMD}"

EXTRA_IMAGECMD:ota-ext4 ?= "-L otaroot -i 4096 -t ext4"
# Enable the ext4 verity feature flag at mkfs time for signed composefs;
# this avoids the need for tune2fs at first boot.
EXTRA_IMAGECMD:ota-ext4:append:cfs-signed = " -O verity"
IMAGE_TYPEDEP:ota-ext4 = "ota"
IMAGE_ROOTFS:task-image-ota-ext4 = "${OTA_SYSROOT}"
IMAGE_CMD:ota-ext4 () {
	ln -sf ${STAGING_DIR_NATIVE}${base_sbindir_native}/mkfs.ext4 ${STAGING_DIR_NATIVE}${base_sbindir_native}/mkfs.ota-ext4
	ln -sf ${STAGING_DIR_NATIVE}${base_sbindir_native}/fsck.ext4 ${STAGING_DIR_NATIVE}${base_sbindir_native}/fsck.ota-ext4
	oe_mkext234fs ota-ext4 ${EXTRA_IMAGECMD}
}
do_image_ota_ext4[depends] += "e2fsprogs-native:do_populate_sysroot"
do_image_wic[depends] += "${@bb.utils.contains('IMAGE_FSTYPES', 'ota-ext4', '%s:do_image_ota_ext4' % d.getVar('PN'), '', d)}"

EXTRA_IMAGECMD:ota-btrfs ?= "-L otaroot -n 4096 --shrink"
IMAGE_TYPEDEP:ota-btrfs = "ota"
IMAGE_ROOTFS:task-image-ota-btrfs = "${OTA_SYSROOT}"
MIN_BTRFS_SIZE ?= "16384"
IMAGE_CMD:ota-btrfs () {
	# Pristine copy from
	# https://git.openembedded.org/openembedded-core/tree/meta/classes-recipe/image_types.bbclass#n103
	size=${ROOTFS_SIZE}
	if [ ${size} -lt ${MIN_BTRFS_SIZE} ] ; then
		size=${MIN_BTRFS_SIZE}
		bbwarn "Rootfs size is too small for BTRFS. Filesystem will be extended to ${size}K"
	fi
	dd if=/dev/zero of=${IMGDEPLOYDIR}/${IMAGE_NAME}.btrfs seek=${size} count=0 bs=1024
	mkfs.btrfs ${EXTRA_IMAGECMD} -r ${OTA_SYSROOT} ${IMGDEPLOYDIR}/${IMAGE_NAME}.btrfs
}
do_image_ota_btrfs[depends] += "btrfs-tools-native:do_populate_sysroot"
do_image_wic[depends] += "${@bb.utils.contains('IMAGE_FSTYPES', 'ota-btrfs', '%s:do_image_ota_btrfs' % d.getVar('PN'), '', d)}"

EXTRA_IMAGECMD:ota-ubifs ?= "${MKUBIFS_ARGS}"
IMAGE_TYPEDEP:ota-ubifs = "ota"
IMAGE_ROOTFS:task-image-ota-ubifs = "${OTA_SYSROOT}"
IMAGE_CMD:ota-ubifs () {
	mkfs.ubifs -r ${OTA_SYSROOT} -o ${IMGDEPLOYDIR}/${IMAGE_NAME}.ota-ubifs ${EXTRA_IMAGECMD}
}
do_image_ota_ubifs[depends] += "mtd-utils-native:do_populate_sysroot"
