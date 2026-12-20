# OSTree deployment
inherit features_check
inherit ${@bb.utils.contains('DISTRO_FEATURES', 'selinux', 'image_types_ostree_selinux', '', d)}

REQUIRED_DISTRO_FEATURES = "usrmerge"

OSTREE_ROOTFS ??= "${WORKDIR}/ostree-rootfs"
PSEUDO_INCLUDE_PATHS .= ",${OSTREE_ROOTFS}"
OSTREE_COMMIT_SUBJECT ??= "Commit-id: ${IMAGE_NAME}"
OSTREE_COMMIT_BODY ??= ""
OSTREE_COMMIT_VERSION ??= "${DISTRO_VERSION}"
OSTREE_UPDATE_SUMMARY ??= "0"
EXTRA_OSTREE_COMMIT ??= ""

BUILD_OSTREE_TARBALL ??= "1"
BUILD_OSTREE_REPO_TARBALL ??= "0"

GARAGE_PUSH_RETRIES ??= "3"
GARAGE_PUSH_RETRIES_SLEEP ??= "0"

SYSTEMD_USED = "${@oe.utils.ifelse(d.getVar('VIRTUAL-RUNTIME_init_manager') == 'systemd', 'true', '')}"

IMAGE_CMD_TAR = "tar --xattrs --xattrs-include=*"
CONVERSION_CMD:tar = "touch ${IMGDEPLOYDIR}/${IMAGE_NAME}.${type}; ${IMAGE_CMD_TAR} --numeric-owner -cf ${IMGDEPLOYDIR}/${IMAGE_NAME}.${type}.tar -C ${TAR_IMAGE_ROOTFS} . || [ $? -eq 1 ]"
CONVERSIONTYPES:append = " tar"

TAR_IMAGE_ROOTFS:task-image-ostree = "${OSTREE_ROOTFS}"
TAR_IMAGE_ROOTFS:task-image-ostreecommit = "${OSTREE_REPO}"

OSTREE_RMDIR_HELPER_MSGTYPE ?= "bbwarn"
ostree_rmdir_helper(){
    if [ -d ${1} ] && [ ! -L ${1} ]; then
        if ! rmdir ${1}; then
            ${OSTREE_RMDIR_HELPER_MSGTYPE} "Data in '${1}' directory is not preserved by OSTree. Consider moving it under '/usr'\n$(find ${1} | tail -n +2)"
            rm -vrf ${1}
        fi
    fi
}

INITRAMFS_MULTICONFIG ?= ""

do_image_ostree[dirs] = "${OSTREE_ROOTFS}"
do_image_ostree[cleandirs] = "${OSTREE_ROOTFS}"
do_image_ostree[depends] = "coreutils-native:do_populate_sysroot virtual/kernel:do_deploy \
                            ${@'' if d.getVar('INITRAMFS_MULTICONFIG') else '${INITRAMFS_IMAGE}:do_image_complete'} \
                            ${@bb.utils.contains('IMAGE_CLASSES', 'uki', '${IMAGE_BASENAME}:do_uki', '', d)}"
# As in kernel.bbclass, an initramfs built in another multiconfig needs an mcdepends.
do_image_ostree[mcdepends] = "${@'mc:${BB_CURRENT_MC}:${INITRAMFS_MULTICONFIG}:${INITRAMFS_IMAGE}:do_image_complete' if d.getVar('INITRAMFS_MULTICONFIG') and d.getVar('INITRAMFS_IMAGE') else ''}"
IMAGE_CMD:ostree () {
    # Copy required as we change permissions on some files.
    ${IMAGE_CMD_TAR} -cf - -S -C ${IMAGE_ROOTFS} -p . | ${IMAGE_CMD_TAR} -xf - -C ${OSTREE_ROOTFS}

    # var/lib and var/cache requires special handling as they are needed by do_rootfs
    ostree_rmdir_helper var/lib
    ostree_rmdir_helper var/cache

    # Just preserve var/local
    find var -mindepth 1 -name local -prune -o -exec ostree_rmdir_helper {} \;

    # Create sysroot directory to which physical sysroot will be mounted
    mkdir sysroot
    ln -sf sysroot/ostree ostree

    # The ESP's mount point when /boot is on XBOOTLDR; a read-only root, such
    # as composefs's, can't have it created at boot
    if [ "${OSTREE_BOOTLOADER}" = "systemd-boot" ] && [ ${@ bb.utils.to_boolean(d.getVar('OSTREE_SEPARATE_BOOT'))} = True ]; then
        mkdir -p efi
    fi

    mkdir -p usr/rootdirs

    mv etc usr/

    if [ -n "${SYSTEMD_USED}" ]; then
        mkdir -p usr/etc/tmpfiles.d
        tmpfiles_conf=usr/etc/tmpfiles.d/00ostree-tmpfiles.conf
        echo "d /var/rootdirs 0755 root root -" >>${tmpfiles_conf}
    else
        mkdir -p usr/etc/init.d
        tmpfiles_conf=usr/etc/init.d/tmpfiles.sh
        echo '#!/bin/sh' > ${tmpfiles_conf}
        echo "mkdir -p /var/rootdirs; chmod 755 /var/rootdirs" >> ${tmpfiles_conf}

        ln -s ../init.d/tmpfiles.sh usr/etc/rcS.d/S20tmpfiles.sh
    fi

    # Preserve OSTREE_BRANCHNAME for future information
    mkdir -p usr/share/sota/
    echo -n "${OSTREE_BRANCHNAME}" > usr/share/sota/branchname

    # Move persistent directories to /var
    dirs="home opt mnt media srv"

    for dir in ${dirs}; do
        ostree_rmdir_helper ${dir}

        if [ -n "${SYSTEMD_USED}" ]; then
            echo "d /var/rootdirs/${dir} 0755 root root -" >>${tmpfiles_conf}
        else
            echo "mkdir -p /var/rootdirs/${dir}; chmod 755 /var/rootdirs/${dir}" >>${tmpfiles_conf}
        fi
        ln -sf var/rootdirs/${dir} ${dir}
    done

    # Recreate the home directories of the image's users, which image_types_ota
    # only copies into the first deployment's /var.
    for homedir in $(awk -F: '$6 ~ "^/home/." { print $6 }' usr/etc/passwd | sort -u); do
        if [ ! -d ${IMAGE_ROOTFS}${homedir} ] || [ -L ${IMAGE_ROOTFS}${homedir} ]; then
            continue
        fi
        mode=$(stat -c %a ${IMAGE_ROOTFS}${homedir})
        uid=$(stat -c %u ${IMAGE_ROOTFS}${homedir})
        gid=$(stat -c %g ${IMAGE_ROOTFS}${homedir})
        user=$(awk -F: -v id=${uid} '$3 == id { print $1; exit }' usr/etc/passwd)
        group=$(awk -F: -v id=${gid} '$3 == id { print $1; exit }' usr/etc/group)
        user=${user:-${uid}}
        group=${group:-${gid}}

        if [ -n "${SYSTEMD_USED}" ]; then
            echo "d /var/rootdirs${homedir} :0${mode} :${user} :${group} -" >>${tmpfiles_conf}
        else
            echo "[ -d /var/rootdirs${homedir} ] || { mkdir -p /var/rootdirs${homedir}; chmod ${mode} /var/rootdirs${homedir}; chown ${user}:${group} /var/rootdirs${homedir}; }" >>${tmpfiles_conf}
        fi
    done

    ostree_rmdir_helper root
    ln -sf var/roothome root

    if [ -n "${SYSTEMD_USED}" ]; then
        echo "d /var/roothome 0700 root root -" >>${tmpfiles_conf}
        echo "d /var/roothome/Downloads 0700 root root -" >>${tmpfiles_conf}
    else
        echo "mkdir -p /var/roothome; chmod 700 /var/roothome" >>${tmpfiles_conf}
        echo "mkdir -p /var/roothome/Downloads; chmod 700 /var/roothome/Downloads" >>${tmpfiles_conf}
    fi

    ostree_rmdir_helper usr/local

    if [ -n "${SYSTEMD_USED}" ]; then
        echo "d /var/usrlocal 0755 root root -" >>${tmpfiles_conf}
    else
        echo "mkdir -p /var/usrlocal; chmod 755 /var/usrlocal" >>${tmpfiles_conf}
    fi

    dirs="bin etc games include lib man sbin share src"

    for dir in ${dirs}; do
        if [ -n "${SYSTEMD_USED}" ]; then
            echo "d /var/usrlocal/${dir} 0755 root root -" >>${tmpfiles_conf}
        else
            echo "mkdir -p /var/usrlocal/${dir}; chmod 755 /var/usrlocal/${dir}" >>${tmpfiles_conf}
        fi
    done

    ln -sf ../var/usrlocal usr/local

    # not used in the ostree deployment, can be removed
    rm -rfv boot/*

    if [ -n "${SYSTEMD_USED}" ] && [ "${OSTREE_BOOTLOADER}" = "systemd-boot" ]; then
        mkdir -p usr/etc/systemd/system
        # bootctl would replace the ESP's systemd-boot, outside of OSTree, when
        # an update brings a newer systemd
        if [ ${@ bb.utils.to_boolean(d.getVar('OSTREE_SYSTEMD_BOOT_UPDATE'))} = False ]; then
            ln -sf /dev/null usr/etc/systemd/system/systemd-boot-update.service
        fi
        # The service would rewrite loader/random-seed on the ESP at every boot;
        # with OSTREE_SEPARATE_BOOT the wic plugin also makes the file read-only
        if [ ${@ bb.utils.to_boolean(d.getVar('OSTREE_SYSTEMD_BOOT_RANDOM_SEED'))} = False ]; then
            ln -sf /dev/null usr/etc/systemd/system/systemd-boot-random-seed.service
        fi
    fi

    # uki is generated at image build time, copy it over
    if "${@bb.utils.contains('IMAGE_CLASSES', 'uki', 'true', 'false', d)}"; then
        kernelver="$(cat ${DEPLOY_DIR_IMAGE}/kernel-abiversion)"
        # vmlinuz needs to exist for ostree to understand the deployment
        cp ${DEPLOY_DIR_IMAGE}/${UKI_FILENAME} usr/lib/modules/${kernelver}/vmlinuz
        ln usr/lib/modules/${kernelver}/vmlinuz usr/lib/modules/${kernelver}/uki.efi
        if [ "${OSTREE_SEALED_UKI}" = "1" ]; then
            # ostree reads the UKI's boot id from ostree-boot-id
            boot_id="$(cat ${DEPLOY_DIR_IMAGE}/${UKI_FILENAME}.boot-id)"
            if [ -z "${boot_id}" ] || ! grep -aoE 'ostree=/ostree/root\.[a-z0-9._-]+' usr/lib/modules/${kernelver}/uki.efi | \
                    grep -qxF "ostree=/ostree/root.${boot_id}"; then
                bbfatal "${UKI_FILENAME} was not built with the sealed boot id '${boot_id}'"
            fi
            echo "${boot_id}" > usr/lib/modules/${kernelver}/ostree-boot-id
        fi
    elif [ "${OSTREE_SEALED_UKI}" = "1" ]; then
        bbfatal "OSTREE_SEALED_UKI needs a UKI: add uki to IMAGE_CLASSES"
    fi

    # Copy image manifest
    cat ${IMAGE_MANIFEST} | cut -d " " -f1,3 > usr/package.manifest
}

IMAGE_TYPEDEP:ostreecommit = "ostree"
do_image_ostreecommit[depends] += "ostree-native:do_populate_sysroot"
do_image_ostreecommit[lockfiles] += "${OSTREE_REPO}/ostree.lock"

# Composefs signing support for ostree commits
require recipes-extended/ostree/gen-cfs-keys.inc

python() {
    cfs_signed_task_setup(d, 'do_image_ostreecommit')
}

# Keep DATETIME in BUILD_ID out of do_uki's signature, as os-release.bb does
BUILD_ID[vardepsexclude] += "DATETIME"

python() {
    if d.getVar('OSTREE_SEALED_UKI') != '1':
        return

    import re
    boot_id = d.getVar('OSTREE_SEALED_BOOT_ID')
    if (not re.fullmatch(r'[a-z0-9._-]{1,64}', boot_id) or boot_id in ('a', 'b')
            or boot_id.endswith('.tmp')):
        bb.fatal("OSTREE_SEALED_BOOT_ID '%s' must be 1 to 64 of a-z, 0-9, '.', '_' and '-', "
                 "and not 'a', 'b' or end in '.tmp'" % boot_id)

    d.setVar('UKI_CMDLINE', '${OSTREE_KERNEL_ARGS} ostree=/ostree/root.${OSTREE_SEALED_BOOT_ID}')
    d.appendVarFlag('do_uki', 'postfuncs', ' sota_uki_boot_id')

    if d.getVar('OSTREE_SYSTEMD_BOOT_TYPE2') != '1':
        return
    if d.getVar('OSTREE_BOOTLOADER') != 'systemd-boot':
        bb.fatal("OSTREE_SYSTEMD_BOOT_TYPE2 needs OSTREE_BOOTLOADER = \"systemd-boot\"")
    if bb.data.inherits_class('uki', d) and d.getVar('UKI_OS_RELEASE', False) is None:
        bb.fatal("OSTREE_SYSTEMD_BOOT_TYPE2 needs uki.bbclass with UKI_OS_RELEASE support")
    d.setVar('UKI_OS_RELEASE', '${WORKDIR}/uki-os-release')
    d.appendVarFlag('do_uki', 'prefuncs', ' sota_uki_os_release')
}

# do_uki does not run again for a new DATETIME; record the boot id it used
python sota_uki_boot_id() {
    path = os.path.join(d.getVar('DEPLOY_DIR_IMAGE'), d.getVar('UKI_FILENAME') + '.boot-id')
    with open(path + '.tmp', 'w') as f:
        f.write(d.getVar('OSTREE_SEALED_BOOT_ID') + '\n')
    os.replace(path + '.tmp', path)
}

# os-release fields systemd-boot would sort type #2 entries by
SOTA_UKI_OS_RELEASE_SKIP = "IMAGE_VERSION VERSION VERSION_ID BUILD_ID"

python sota_uki_os_release() {
    skip = d.getVar('SOTA_UKI_OS_RELEASE_SKIP').split()
    src = d.getVar('RECIPE_SYSROOT') + d.getVar('prefix') + '/lib/os-release'
    with open(src) as f:
        lines = [l for l in f if l.split('=', 1)[0].strip() not in skip]
    with open(d.getVar('UKI_OS_RELEASE'), 'w') as f:
        f.writelines(lines)
}

EXTRA_OSTREE_COMMIT:append:cfs-signed = " \
    --generate-composefs-metadata \
    --sign-from-file=${CFS_SIGN_KEYDIR}/${CFS_SIGN_KEYNAME}.sec \
    --sign-type=ed25519 \
"

IMAGE_CMD:ostreecommit () {
    if ! ostree --repo=${OSTREE_REPO} refs 2>&1 > /dev/null; then
        ostree --repo=${OSTREE_REPO} init --mode=archive-z2
    fi

    # Apply generic configurations to the main ostree repository; they are
    # specified as a series of "key:value ..." pairs.
    for cfg in ${OSTREE_REPO_CONFIG}; do
        ostree config --repo=${OSTREE_REPO} set \
               "$(echo "${cfg}" | cut -d ":" -f1)" \
               "$(echo "${cfg}" | cut -d ":" -f2-)"
    done

    # Commit the result
    ostree_target_hash=$(ostree --repo=${OSTREE_REPO} commit \
           --tree=dir=${OSTREE_ROOTFS} \
           --skip-if-unchanged \
           --branch=${OSTREE_BRANCHNAME} \
           --subject="${OSTREE_COMMIT_SUBJECT}" \
           --body="${OSTREE_COMMIT_BODY}" \
           --add-metadata-string=version="${OSTREE_COMMIT_VERSION}" \
           ${EXTRA_OSTREE_COMMIT})

    echo $ostree_target_hash > ${WORKDIR}/ostree_manifest

    if [ ${@ oe.types.boolean('${OSTREE_UPDATE_SUMMARY}')} = True ]; then
        ostree --repo=${OSTREE_REPO} summary -u
    fi
}

IMAGE_TYPEDEP:ostreepush = "ostreecommit"
do_image_ostreepush[depends] += "aktualizr-native:do_populate_sysroot ca-certificates-native:do_populate_sysroot"
do_image_ostreepush[lockfiles] += "${OSTREE_REPO}/ostree.lock"
do_image_ostreepush[network] = "1"
IMAGE_CMD:ostreepush () {
    if [ -n "${SOTA_PACKED_CREDENTIALS}" ]; then
        if [ -e ${SOTA_PACKED_CREDENTIALS} ]; then
            garage-push --loglevel 0 --repo=${OSTREE_REPO} \
                        --ref=${OSTREE_BRANCHNAME} \
                        --credentials=${SOTA_PACKED_CREDENTIALS} \
                        --cacert=${STAGING_ETCDIR_NATIVE}/ssl/certs/ca-certificates.crt
        else
            bbwarn "SOTA_PACKED_CREDENTIALS file does not exist."
        fi
    fi
}

IMAGE_TYPEDEP:garagesign = "ostreepush"
do_image_garagesign[depends] += "unzip-native:do_populate_sysroot"
# This lock solves OTA-1866, which is that removing GARAGE_SIGN_REPO while using
# garage-sign simultaneously for two images often causes problems.
do_image_garagesign[lockfiles] += "${DEPLOY_DIR_IMAGE}/garagesign.lock"
do_image_garagesign[network] = "1"
IMAGE_CMD:garagesign () {
    if [ -n "${SOTA_PACKED_CREDENTIALS}" ]; then
        # if credentials are issued by a server that doesn't support offline signing, exit silently
        unzip -p ${SOTA_PACKED_CREDENTIALS} root.json targets.pub targets.sec tufrepo.url 2>&1 >/dev/null || exit 0

        java_version=$( java -version 2>&1 | awk -F '"' '/version/ {print $2}' )
        if [ "${java_version}" = "" ]; then
            bbfatal "Java is required for synchronization with update backend, but is not installed on the host machine"
        elif [ "${java_version}" \< "1.8" ]; then
            bbfatal "Java version >= 8 is required for synchronization with update backend"
        fi

        rm -rf ${GARAGE_SIGN_REPO}
        ${GARAGE_SIGN_TOOL} init --repo tufrepo \
                         --home-dir ${GARAGE_SIGN_REPO} \
                         --credentials ${SOTA_PACKED_CREDENTIALS}

        ostree_target_hash=$(cat ${WORKDIR}/ostree_manifest)

        # Use OSTree target hash as version if none was provided by the user
        target_version=${ostree_target_hash}
        if [ -n "${GARAGE_TARGET_VERSION}" ]; then
            target_version=${GARAGE_TARGET_VERSION}
            bbwarn "Target version is overriden with GARAGE_TARGET_VERSION variable. This is a dangerous operation! See https://docs.ota.here.com/ota-client/latest/build-configuration.html#_overriding_target_version"
        elif [ -e "${STAGING_DATADIR_NATIVE}/target_version" ]; then
            target_version=$(cat "${STAGING_DATADIR_NATIVE}/target_version")
            bbwarn "Target version is overriden with target_version file. This is a dangerous operation! See https://docs.ota.here.com/ota-client/latest/build-configuration.html#_overriding_target_version"
        fi

        # Push may fail due to race condition when multiple build machines try to push simultaneously
        #   in which case targets.json should be pulled again and the whole procedure repeated
        push_success=0
        target_url=""
        if [ -n "${GARAGE_TARGET_URL}" ]; then
            target_url="--url ${GARAGE_TARGET_URL}"
        fi
        target_expiry=""
        if [ -n "${GARAGE_TARGET_EXPIRES}" ] && [ -n "${GARAGE_TARGET_EXPIRE_AFTER}" ]; then
            bbfatal "Both GARAGE_TARGET_EXPIRES and GARAGE_TARGET_EXPIRE_AFTER are set. Only one can be set at a time."
        elif [ -n "${GARAGE_TARGET_EXPIRES}" ]; then
            target_expiry="--expires ${GARAGE_TARGET_EXPIRES}"
        elif [ -n "${GARAGE_TARGET_EXPIRE_AFTER}" ]; then
            target_expiry="--expire-after ${GARAGE_TARGET_EXPIRE_AFTER}"
        else
            target_expiry="--expire-after 1M"
        fi

        for push_retries in $( seq ${GARAGE_PUSH_RETRIES} ); do
            ${GARAGE_SIGN_TOOL} targets pull --repo tufrepo \
                                     --home-dir ${GARAGE_SIGN_REPO}
            ${GARAGE_SIGN_TOOL} targets add --repo tufrepo \
                                    --home-dir ${GARAGE_SIGN_REPO} \
                                    --name ${GARAGE_TARGET_NAME} \
                                    --format OSTREE \
                                    --version ${target_version} \
                                    --length 0 \
                                    ${target_url} \
                                    --sha256 ${ostree_target_hash} \
                                    --hardwareids ${SOTA_HARDWARE_ID}
            if [ -n "${GARAGE_CUSTOMIZE_TARGET}" ]; then
                bbplain "Running command(${GARAGE_CUSTOMIZE_TARGET}) to customize target"
                ${GARAGE_CUSTOMIZE_TARGET} \
                    ${GARAGE_SIGN_REPO}/tufrepo/roles/unsigned/targets.json \
                    ${GARAGE_TARGET_NAME}-${target_version}
            fi
            ${GARAGE_SIGN_TOOL} targets sign --repo tufrepo \
                                     --home-dir ${GARAGE_SIGN_REPO} \
                                     ${target_expiry} \
                                     --key-name=targets
            errcode=0
            ${GARAGE_SIGN_TOOL} targets push --repo tufrepo \
                                     --home-dir ${GARAGE_SIGN_REPO} || errcode=$?
            if [ "$errcode" -eq "0" ]; then
                push_success=1
                break
            else
                bbwarn "Push to garage repository has failed with errcode ${errcode}, retrying ${push_retries}/${GARAGE_PUSH_RETRIES}"
                if [ "${GARAGE_PUSH_RETRIES_SLEEP}" -ne "0" ]; then
                    ramdom="$(date +%s%N | cut -b10-19)"
                    sleep="$(expr ${ramdom} % ${GARAGE_PUSH_RETRIES_SLEEP} + 1)"
                    bbdebug 1 "Push to garage repository in ${sleep} seconds"
                    sleep ${sleep}
                fi
            fi
        done
        rm -rf ${GARAGE_SIGN_REPO}

        if [ "$push_success" -ne "1" ]; then
            bbfatal_log "Couldn't push to garage repository"
        fi
    fi
}

IMAGE_TYPEDEP:garagecheck = "garagesign"
do_image_garagecheck[network] = "1"
IMAGE_CMD:garagecheck () {
    if [ -n "${SOTA_PACKED_CREDENTIALS}" ]; then
        # if credentials are issued by a server that doesn't support offline signing, exit silently
        unzip -p ${SOTA_PACKED_CREDENTIALS} root.json targets.pub targets.sec tufrepo.url 2>&1 >/dev/null || exit 0

        ostree_target_hash=$(cat ${WORKDIR}/ostree_manifest)

        garage-check --ref=${ostree_target_hash} \
                     --credentials=${SOTA_PACKED_CREDENTIALS} \
                     --cacert=${STAGING_ETCDIR_NATIVE}/ssl/certs/ca-certificates.crt
    fi
}
# vim:set ts=4 sw=4 sts=4 expandtab:
