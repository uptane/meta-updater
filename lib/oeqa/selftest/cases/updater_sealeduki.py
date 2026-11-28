# SPDX-License-Identifier: MIT

"""Metadata checks for the sealed UKI support."""

from oeqa.selftest.case import OESelftestTestCase
from oeqa.utils.commands import bitbake, get_bb_vars


class SealedUkiTests(OESelftestTestCase):
    config = '''\
MACHINE = "qemux86-64"
OSTREE_BOOTLOADER = "systemd-boot"
IMAGE_CLASSES += "uki"
OSTREE_KERNEL_ARGS = "root=LABEL=otaroot console=ttyS0"
OSTREE_SEALED_UKI = "0"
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
