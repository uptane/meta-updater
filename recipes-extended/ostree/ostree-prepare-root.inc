# Based on ostree-prepare-root.inc from https://github.com/torizon/meta-toradex-torizon
#
# Configuration that goes into prepare-root.conf (see ostree-prepare-root manual):
#
# - PREP_ROOT_ETC_TRANSIENT: whether /etc is transient ("true" or "false")
# - PREP_ROOT_CFS_ENABLED: enabling of composefs ("yes", "no", "maybe", "verity" or "signed";
#   the last two need cfs-signed)
#
PREP_ROOT_ETC_TRANSIENT ?= "true"
PREP_ROOT_CFS_ENABLED_DEFAULT = "no"
PREP_ROOT_CFS_ENABLED_DEFAULT:cfs-support = "yes"
PREP_ROOT_CFS_ENABLED_DEFAULT:cfs-signed = "signed"
PREP_ROOT_CFS_ENABLED ?= "${PREP_ROOT_CFS_ENABLED_DEFAULT}"

write_prepare_root_config() {
    local outfile="${1}"

    if [ -z "${outfile}" ]; then
        bbfatal "write_prepare_root_config: output file name required"
    fi

    cat >${outfile} <<EOF
[etc]
transient = ${PREP_ROOT_ETC_TRANSIENT}

[composefs]
enabled = ${PREP_ROOT_CFS_ENABLED}

[sysroot]
readonly = false
EOF
}
