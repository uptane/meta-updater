# SPDX-License-Identifier: MIT

"""Metadata checks for the systemd-boot configuration."""

import re

from oeqa.selftest.case import OESelftestTestCase
from oeqa.utils.commands import bitbake, get_bb_var, get_bb_vars, runCmd


def task_body(output, task):
    """The body of a shell task in bitbake -e output."""
    match = re.search(r'^%s\(\) \{\n(.*?)^\}' % task, output, re.M | re.S)
    if not match:
        raise AssertionError('%s not found in the bitbake -e output' % task)
    return match.group(1)


class SystemdBootTimeoutTests(OESelftestTestCase):
    config = '''\
MACHINE = "qemux86-64"
SOTA_MACHINE = "intel"
OSTREE_BOOTLOADER = "systemd-boot"
IMAGE_FSTYPES = "ota-esp wic"
'''

    def test_default_timeout(self):
        self.write_config(self.config)
        self.assertEqual(get_bb_var('OSTREE_SYSTEMD_BOOT_TIMEOUT',
                                    'core-image-minimal'), '')

    def test_timeout_values_and_wic_export(self):
        for timeout in ('', '0', '5', '0005', '4294967293',
                        'menu-hidden', 'menu-force', 'menu-disabled'):
            with self.subTest(timeout=timeout):
                self.write_config(self.config +
                                  'OSTREE_SYSTEMD_BOOT_TIMEOUT = "%s"\n' % timeout)
                variables = get_bb_vars(['OSTREE_SYSTEMD_BOOT_TIMEOUT', 'WICVARS'],
                                        'core-image-minimal')
                self.assertEqual(variables['OSTREE_SYSTEMD_BOOT_TIMEOUT'] or '',
                                 timeout)
                self.assertIn('OSTREE_SYSTEMD_BOOT_TIMEOUT',
                              variables['WICVARS'].split())

    def test_invalid_timeout(self):
        for timeout in ('-1', '1.5', 'menu-disable', '5 editor no',
                        ' 5', '5 ', '4294967294', '4294967295', '4294967296'):
            with self.subTest(timeout=timeout):
                self.write_config(self.config +
                                  'OSTREE_SYSTEMD_BOOT_TIMEOUT = "%s"\n' % timeout)
                result = bitbake('-e core-image-minimal', ignore_status=True)
                self.assertNotEqual(result.status, 0)
                self.assertIn('OSTREE_SYSTEMD_BOOT_TIMEOUT must be', result.output)

    def test_timeout_is_specific_to_systemd_boot(self):
        self.write_config(self.config + '''\
OSTREE_BOOTLOADER = "grub"
OSTREE_SYSTEMD_BOOT_TIMEOUT = "not-a-systemd-boot-timeout"
''')
        self.assertEqual(get_bb_var('OSTREE_BOOTLOADER', 'core-image-minimal'),
                         'grub')


class SeparateBootTests(OESelftestTestCase):
    """OSTREE_SEPARATE_BOOT with systemd-boot: /boot on XBOOTLDR, next to the ESP."""
    # sota.bbclass sets SOTA_MACHINE:qemux86-64, which a plain assignment can't
    # override; the wks file is chosen in sota_intel.bbclass
    config = '''\
MACHINE = "qemux86-64"
SOTA_MACHINE:qemux86-64 = "intel"
OSTREE_BOOTLOADER = "systemd-boot"
IMAGE_FSTYPES = "wic"
'''
    image = 'core-image-minimal'

    def test_xbootldr_layout(self):
        self.write_config(self.config + 'OSTREE_SEPARATE_BOOT = "1"\n')
        variables = get_bb_vars(['WKS_FILE', 'OSTREE_EFI_SIZE', 'OSTREE_WKS_EFI_SIZE',
                                 'OSTREE_WKS_XBOOTLDR_SIZE', 'WICVARS'], self.image)
        self.assertEqual(variables['WKS_FILE'], 'efiimage-sota-xbootldr.wks.in')
        size = '--fixed-size %sK' % variables['OSTREE_EFI_SIZE']
        self.assertEqual(variables['OSTREE_WKS_EFI_SIZE'], size)
        self.assertEqual(variables['OSTREE_WKS_XBOOTLDR_SIZE'], size)
        self.assertIn('OTA_EFI', variables['WICVARS'].split())
        body = task_body(bitbake('-e %s' % self.image).output, 'do_image_ostree')
        self.assertRegex(body, r'\[ True = True \]; then\n\s*mkdir -p efi\n')

    def test_ota_esp_refused(self):
        self.write_config(self.config + 'OSTREE_SEPARATE_BOOT = "1"\nIMAGE_FSTYPES = "ota-esp wic"\n')
        result = bitbake('-e %s' % self.image, ignore_status=True)
        self.assertNotEqual(result.status, 0)
        self.assertIn('ota-esp is not supported with OSTREE_SEPARATE_BOOT', result.output)

    def test_single_esp_without_option(self):
        self.write_config(self.config)
        variables = get_bb_vars(['WKS_FILE', 'OSTREE_EFI_SIZE', 'OSTREE_WKS_EFI_SIZE'],
                                self.image)
        self.assertEqual(variables['WKS_FILE'], 'efiimage-sota.wks.in')
        self.assertEqual(variables['OSTREE_WKS_EFI_SIZE'],
                         '--size %sK' % variables['OSTREE_EFI_SIZE'])
        body = task_body(bitbake('-e %s' % self.image).output, 'do_image_ostree')
        self.assertRegex(body, r'\[ False = True \]; then\n\s*mkdir -p efi\n')

    def test_grub_ignores_option(self):
        self.write_config(self.config + 'OSTREE_BOOTLOADER = "grub"\nOSTREE_SEPARATE_BOOT = "1"\n')
        variables = get_bb_vars(['WKS_FILE', 'OSTREE_EFI_SIZE', 'OSTREE_WKS_EFI_SIZE'],
                                self.image)
        self.assertEqual(variables['WKS_FILE'], 'efiimage-sota.wks.in')
        self.assertEqual(variables['OSTREE_WKS_EFI_SIZE'],
                         '--size %sK' % variables['OSTREE_EFI_SIZE'])

    def test_systemd_boot_from_deploy_dir(self):
        for separate_boot in ('0', '1'):
            with self.subTest(separate_boot=separate_boot):
                self.write_config(self.config + 'OSTREE_SEPARATE_BOOT = "%s"\n' % separate_boot)
                depends = runCmd('bitbake-getvar -r %s --value -f depends do_image_ota'
                                 % self.image).output
                self.assertIn('systemd-boot:do_deploy', depends.split())
                deploy_dir = get_bb_var('DEPLOY_DIR_IMAGE', self.image)
                body = task_body(bitbake('-e %s' % self.image).output, 'do_image_ota')
                self.assertIn('install -D %s/systemd-boot' % deploy_dir, body)
                self.assertNotIn('/systemd/boot/efi/systemd-boot', body)


class SystemdBootMaskTests(OESelftestTestCase):
    """The systemd-boot units that would write the ESP outside OSTree."""
    config = SeparateBootTests.config
    image = 'core-image-minimal'

    def assertMasked(self, unit, masked):
        body = task_body(bitbake('-e %s' % self.image).output, 'do_image_ostree')
        self.assertRegex(body, r'\[ %s = False \]; then\n\s*ln -sf /dev/null usr/etc/systemd/system/%s\n'
                         % (not masked, re.escape(unit)))

    def test_update_masked_by_default(self):
        self.write_config(self.config)
        self.assertEqual(get_bb_var('OSTREE_SYSTEMD_BOOT_UPDATE', self.image), '0')
        self.assertMasked('systemd-boot-update.service', True)

    def test_update_kept(self):
        self.write_config(self.config + 'OSTREE_SYSTEMD_BOOT_UPDATE = "1"\n')
        self.assertMasked('systemd-boot-update.service', False)

    def test_nothing_masked_with_grub(self):
        self.write_config(self.config + 'OSTREE_BOOTLOADER = "grub"\n')
        body = task_body(bitbake('-e %s' % self.image).output, 'do_image_ostree')
        self.assertRegex(body, r'\[ "grub" = "systemd-boot" \]; then\n\s*mkdir -p usr/etc/systemd/system\n')

    def test_random_seed_masked_with_separate_boot(self):
        self.write_config(self.config + 'OSTREE_SEPARATE_BOOT = "1"\n')
        variables = get_bb_vars(['OSTREE_SYSTEMD_BOOT_RANDOM_SEED', 'WICVARS'], self.image)
        self.assertEqual(variables['OSTREE_SYSTEMD_BOOT_RANDOM_SEED'], '0')
        for name in ('OSTREE_SEPARATE_BOOT', 'OSTREE_SYSTEMD_BOOT_RANDOM_SEED'):
            self.assertIn(name, variables['WICVARS'].split())
        self.assertMasked('systemd-boot-random-seed.service', True)

    def test_random_seed_kept_on_single_esp(self):
        self.write_config(self.config)
        self.assertEqual(get_bb_var('OSTREE_SYSTEMD_BOOT_RANDOM_SEED', self.image), '1')
        self.assertMasked('systemd-boot-random-seed.service', False)
