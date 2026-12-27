# SPDX-License-Identifier: GPL-2.0-or-later
"""When the sign-in screen may start, against made-up /sys and /run folders."""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import display_ready  # noqa: E402


class Computer:
    """A /sys and /run with the cards and drivers a test gives it."""

    def __init__(self, test):
        self.folder = tempfile.TemporaryDirectory()
        test.addCleanup(self.folder.cleanup)
        self.sys = os.path.join(self.folder.name, 'sys')
        self.run = os.path.join(self.folder.name, 'run')
        os.makedirs(os.path.join(self.sys, 'class/drm'))
        os.makedirs(os.path.join(self.run, 'udev'))

    def card(self, name, device, driver=None, connectors=()):
        """A card on DEVICE, bound to the platform or PCI DRIVER when one is given."""
        home = os.path.join(self.sys, 'devices', device)
        os.makedirs(os.path.join(home, 'drm', name))
        if driver:
            where = os.path.join(self.sys, 'bus/drivers', driver)
            os.makedirs(where, exist_ok=True)
            os.symlink(where, os.path.join(home, 'driver'))
        os.symlink(home, os.path.join(home, 'drm', name, 'device'))
        os.symlink(os.path.join(home, 'drm', name), os.path.join(self.sys, 'class/drm', name))
        for connector in connectors:
            os.makedirs(os.path.join(home, 'drm', name, f'{name}-{connector}'))
            os.symlink(os.path.join(home, 'drm', name, f'{name}-{connector}'),
                       os.path.join(self.sys, 'class/drm', f'{name}-{connector}'))

    def remove(self, name):
        os.unlink(os.path.join(self.sys, 'class/drm', name))

    def busy(self, yes):
        queue = os.path.join(self.run, 'udev/queue')
        if yes:
            open(queue, 'w').close()
        elif os.path.exists(queue):
            os.unlink(queue)

    def cards(self):
        return display_ready.firmware_cards(self.sys)

    def loading(self):
        return display_ready.loading(self.run)


class Clock:
    """Time that only passes in sleep(), where a test can change the computer."""

    def __init__(self, during=None):
        self.now = 100.0
        self.during = during or (lambda seconds: None)

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds
        self.during(self.now - 100.0)


class FirmwareCards(unittest.TestCase):
    def test_only_cards_of_the_firmware_count(self):
        computer = Computer(self)
        computer.card('card0', 'platform/simple-framebuffer.0', 'simple-framebuffer', ['Unknown-1'])
        computer.card('card1', 'pci0000:00/0000:03:00.0', 'amdgpu', ['Writeback-1'])
        computer.card('card2', 'pci0000:00/0000:67:00.0', 'amdgpu', ['eDP-1', 'DP-1'])
        self.assertEqual(computer.cards(), ['card0'])

    def test_each_firmware_driver_of_the_kernel(self):
        for driver in ('simple-framebuffer', 'efi-framebuffer', 'vesa-framebuffer', 'of-display'):
            computer = Computer(self)
            computer.card('card0', f'platform/{driver}.0', driver)
            self.assertEqual(computer.cards(), ['card0'], driver)

    def test_a_card_whose_driver_is_not_bound_yet_and_no_cards_at_all(self):
        computer = Computer(self)
        self.assertEqual(computer.cards(), [])
        computer.card('card0', 'pci0000:00/0000:00:02.0')
        computer.card('card10', 'platform/vkms', 'vkms')
        self.assertEqual(computer.cards(), [])
        self.assertEqual(display_ready.firmware_cards(os.path.join(computer.sys, 'missing')), [])


class Wait(unittest.TestCase):
    def wait(self, computer, clock):
        return display_ready.wait(computer.cards, computer.loading, clock=clock, sleep=clock.sleep)

    def test_a_real_driver_is_already_there(self):
        # A virtual machine, or a driver from the initramfs: no wait at all.
        computer = Computer(self)
        computer.card('card0', 'pci0000:00/0000:00:01.0', 'virtio-pci', ['Virtual-1'])
        computer.busy(True)
        clock = Clock()
        self.assertEqual(self.wait(computer, clock), ('driver', 0.0))

    def test_the_driver_replaces_the_firmware_card_while_other_devices_still_load(self):
        # The laptop this was written for: simpledrm, then two cards of amdgpu.
        computer = Computer(self)
        computer.card('card0', 'platform/simple-framebuffer.0', 'simple-framebuffer', ['Unknown-1'])
        computer.busy(True)

        steps = []

        def boot(seconds):
            steps.append(seconds)
            if len(steps) == 10:
                computer.card('card1', 'pci0000:00/0000:03:00.0', 'amdgpu', ['Writeback-1'])
            if len(steps) == 23:
                computer.remove('card0')
                computer.card('card2', 'pci0000:00/0000:67:00.0', 'amdgpu', ['eDP-1'])
        clock = Clock(boot)
        state, seconds = self.wait(computer, clock)
        self.assertEqual(state, 'driver')
        self.assertAlmostEqual(seconds, 2.3, places=1)

    def test_no_driver_claims_the_card(self):
        # The firmware's display is all there will be. Do not wait out the limit.
        computer = Computer(self)
        computer.card('card0', 'platform/simple-framebuffer.0', 'simple-framebuffer')
        computer.busy(True)
        clock = Clock(lambda seconds: computer.busy(seconds < 0.75))
        state, seconds = self.wait(computer, clock)
        self.assertEqual(state, 'firmware')
        self.assertLess(seconds, 1.0)
        # And at once when udev has nothing left by the time this runs.
        self.assertEqual(self.wait(computer, Clock()), ('firmware', 0.0))

    def test_the_driver_finishes_as_udev_does(self):
        computer = Computer(self)
        computer.card('card0', 'platform/simple-framebuffer.0', 'simple-framebuffer')
        looks = []

        def busy():
            # Between the look at the cards and this one the driver took over.
            looks.append(1)
            computer.remove('card0')
            return False
        self.assertEqual(display_ready.wait(computer.cards, busy, clock=Clock())[0], 'driver')
        self.assertEqual(len(looks), 1)

    def test_drivers_still_load_at_the_limit(self):
        computer = Computer(self)
        computer.card('card0', 'platform/efi-framebuffer.0', 'efi-framebuffer')
        computer.busy(True)
        clock = Clock()
        state, seconds = self.wait(computer, clock)
        self.assertEqual(state, 'late')
        self.assertGreaterEqual(seconds, display_ready.LIMIT)
        self.assertLess(seconds, display_ready.LIMIT + 2 * display_ready.STEP)

    def test_what_is_said(self):
        # One line for the journal in each case, and never a failure: greetd starts either way.
        import contextlib
        import io
        for cards, state, expected in (
                (['card0'], ('driver', 2.34), 'took over from card0 after 2.3 s'),
                ([], ('driver', 0.0), ''),
                (['card0'], ('firmware', 0.1), 'No driver took over from card0'),
                (['card0'], ('late', 15.0), 'still loading after 15 s')):
            out = io.StringIO()
            real = display_ready.firmware_cards, display_ready.wait
            display_ready.firmware_cards = lambda cards=cards: cards
            display_ready.wait = lambda *_, state=state: state
            try:
                with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
                    self.assertEqual(display_ready.main(), 0)
            finally:
                display_ready.firmware_cards, display_ready.wait = real
            self.assertIn(expected, out.getvalue())
            self.assertEqual(bool(out.getvalue()), bool(expected))


if __name__ == '__main__':
    unittest.main()
