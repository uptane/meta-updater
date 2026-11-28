# SPDX-License-Identifier: MIT

"""Metadata checks for the sealed UKI support."""

import re

from oeqa.selftest.case import OESelftestTestCase
from oeqa.utils.commands import bitbake, get_bb_vars

REPO_CONFIG_TYPE2 = r'for cfg in [^;\n]*sysroot\.sd-boot-type2:true'


def image_ota_task(output):
    """The body of do_image_ota in bitbake -e output."""
    match = re.search(r'^do_image_ota\(\) \{\n(.*?)^\}', output, re.M | re.S)
    if not match:
        raise AssertionError('do_image_ota not found in the bitbake -e output')
    return match.group(1)


class SealedUkiTests(OESelftestTestCase):
    config = '''\
MACHINE = "qemux86-64"
OSTREE_BOOTLOADER = "systemd-boot"
IMAGE_CLASSES += "uki"
OSTREE_KERNEL_ARGS = "root=LABEL=otaroot console=ttyS0"
OSTREE_SEALED_UKI = "0"
OSTREE_SYSTEMD_BOOT_TYPE2 = "0"
'''
    image = 'core-image-minimal'

    def test_unsealed(self):
        self.write_config(self.config)
        variables = get_bb_vars(['UKI_CMDLINE'], self.image)
        self.assertNotIn('ostree=', variables['UKI_CMDLINE'] or '')

    def test_sealed_command_line(self):
        self.write_config(self.config + '''\
OSTREE_SEALED_UKI = "1"
OSTREE_SEALED_BOOT_ID = "rel-1"
''')
        variables = get_bb_vars(['UKI_CMDLINE'], self.image)
        self.assertEqual(variables['UKI_CMDLINE'],
                         'root=LABEL=otaroot console=ttyS0 ostree=/ostree/root.rel-1')

    def test_boot_id_default(self):
        self.write_config(self.config + 'OSTREE_SEALED_UKI = "1"\nBUILD_ID = "1234-1"\n')
        variables = get_bb_vars(['OSTREE_SEALED_BOOT_ID'], self.image)
        self.assertEqual(variables['OSTREE_SEALED_BOOT_ID'], '1234-1')

        self.write_config(self.config + 'OSTREE_SEALED_UKI = "1"\nBUILD_ID = ""\n')
        variables = get_bb_vars(['OSTREE_SEALED_BOOT_ID', 'DATETIME'], self.image)
        self.assertEqual(variables['OSTREE_SEALED_BOOT_ID'], variables['DATETIME'])

    def test_invalid_boot_id(self):
        for boot_id in ('RC1', '2026.11+3', 'a', 'x.tmp'):
            with self.subTest(boot_id=boot_id):
                self.write_config(self.config + '''\
OSTREE_SEALED_UKI = "1"
OSTREE_SEALED_BOOT_ID = "%s"
''' % boot_id)
                result = bitbake('-e %s' % self.image, ignore_status=True)
                self.assertNotEqual(result.status, 0)
                self.assertIn("OSTREE_SEALED_BOOT_ID '%s' must be" % boot_id, result.output)

    def test_systemd_boot_type2(self):
        self.write_config(self.config)
        has_os_release = get_bb_vars(['UKI_OS_RELEASE'], self.image)['UKI_OS_RELEASE'] is not None
        self.write_config(self.config + '''\
OSTREE_SEALED_UKI = "1"
OSTREE_SEALED_BOOT_ID = "rel-1"
OSTREE_SYSTEMD_BOOT_TYPE2 = "1"
''')
        if not has_os_release:
            result = bitbake('-e %s' % self.image, ignore_status=True)
            self.assertNotEqual(result.status, 0)
            self.assertIn('needs uki.bbclass with UKI_OS_RELEASE support', result.output)
            return
        variables = get_bb_vars(['UKI_OS_RELEASE', 'WORKDIR'], self.image)
        self.assertEqual(variables['UKI_OS_RELEASE'], variables['WORKDIR'] + '/uki-os-release')
        # Check the generated task, not just the variable.
        self.assertRegex(image_ota_task(bitbake('-e %s' % self.image).output), REPO_CONFIG_TYPE2)

    def test_systemd_boot_type2_needs_sealed_uki(self):
        self.write_config(self.config + 'OSTREE_SYSTEMD_BOOT_TYPE2 = "1"\n')
        self.assertNotRegex(image_ota_task(bitbake('-e %s' % self.image).output),
                            REPO_CONFIG_TYPE2)

    def test_systemd_boot_type2_needs_systemd_boot(self):
        self.write_config(self.config + '''\
OSTREE_SEALED_UKI = "1"
OSTREE_SEALED_BOOT_ID = "rel-1"
OSTREE_SYSTEMD_BOOT_TYPE2 = "1"
OSTREE_BOOTLOADER = "grub"
''')
        result = bitbake('-e %s' % self.image, ignore_status=True)
        self.assertNotEqual(result.status, 0)
        self.assertIn('OSTREE_SYSTEMD_BOOT_TYPE2 needs OSTREE_BOOTLOADER', result.output)
