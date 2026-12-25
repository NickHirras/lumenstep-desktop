# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic placements. No GPU driver or power service is contacted."""
from dataclasses import replace
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()
import local_backends
import local_policy as policy


class Placement(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.cpu = local_backends.cpu(self.root)
        self.gpu = replace(self.cpu, id='vulkan:a', node=Path('/dev/dri/renderD128'))
        self.second = replace(self.gpu, id='vulkan:b', node=Path('/dev/dri/renderD129'))
        self.npu = replace(self.cpu, id='ryzen:test', requires_optimization=True, fastflow=True)
        self.devices = [self.npu, self.gpu, self.second, self.cpu]
        self.busy = self.enterContext(patch.object(policy.local_metrics, 'gpu_busy', return_value=None))
        self.rows = {d.id: {} for d in self.devices}

    def trial(self, device, seconds, ram=500, vram=500):
        self.rows[device.id] = dict(startup=seconds, cold_first=.01, cold_total=seconds,
                                    warm_first=.01, warm_total=seconds, ram_mib=ram, vram_mib=vram)

    def order(self, mode='automatic', **kwargs):
        options = dict(on_ac=True, saver=False, pressure=False, grammar=False)
        return policy.candidates(self.devices, self.rows, mode, **(options | kwargs))

    def test_power_and_contended_graphics(self):
        self.assertEqual(self.order(), self.devices[1:])
        self.assertEqual(self.order('balanced')[0], self.cpu)
        self.trial(self.cpu, 3)
        self.trial(self.gpu, 1)
        self.trial(self.second, 2)
        self.assertEqual(self.order()[0], self.gpu)
        self.assertEqual(self.order(on_ac=False)[0], self.cpu)
        self.assertEqual(self.order('performance', on_ac=False)[0], self.gpu)
        self.assertEqual(self.order('performance', saver=True)[0], self.cpu)
        self.assertEqual(self.order('battery')[0], self.cpu)
        self.assertEqual(self.order('gpu-free'), [self.cpu])
        self.busy.side_effect = lambda node: 85 if node == self.gpu.node else 0
        self.assertEqual(self.order()[0], self.second)
        self.assertEqual(self.order('performance')[0], self.gpu)
        self.busy.side_effect = lambda _: 100
        self.assertEqual(self.order()[0], self.cpu)

    def test_cold_start_and_sustained_speed_can_have_different_winners(self):
        self.trial(self.cpu, 1)
        self.trial(self.gpu, .5)
        self.rows[self.gpu.id].update(startup=4, tokens_per_second=110)
        self.rows['cpu'].update(tokens_per_second=45)
        self.assertEqual(self.order()[0], self.cpu)
        self.assertEqual(self.order('performance')[0], self.gpu)
        del self.rows['cpu']['tokens_per_second']
        self.assertEqual(self.order('performance')[0], self.gpu)
        self.rows[self.gpu.id]['warm_total'] = 2
        self.assertEqual(self.order('performance')[0], self.cpu)

    def test_balanced_compromise_and_memory_pressure(self):
        self.trial(self.cpu, 1.2, ram=1000)
        self.trial(self.gpu, 1, ram=700, vram=900)
        self.trial(self.second, 1.1, ram=300, vram=400)
        self.assertEqual(self.order('balanced')[0], self.cpu)
        self.trial(self.cpu, 2, ram=1000)
        self.assertEqual(self.order('balanced')[0], self.second)
        self.assertEqual(self.order(pressure=True)[0], self.second)
        self.assertEqual(self.order()[0], self.gpu)

    def test_only_winning_npu_is_eligible_and_grammar_stays_constrained(self):
        self.trial(self.cpu, 1)
        self.trial(self.npu, 2)
        for mode in policy.MODES:
            self.assertNotIn(self.npu, self.order(mode))
        self.trial(self.npu, .5)
        self.assertEqual(self.order()[0], self.npu)
        self.assertNotIn(self.npu, self.order(grammar=True))
        self.rows[self.npu.id]['startup'] = 300
        self.assertNotIn(self.npu, self.order())

    def test_adreno_only_after_winning_and_yields_to_a_busy_gpu(self):
        adreno = replace(self.gpu, id='adreno:a', requires_optimization=True)
        self.devices.insert(0, adreno)
        self.assertNotIn(adreno, self.order())
        self.trial(self.cpu, 2)
        self.trial(adreno, 1)
        self.assertEqual(self.order()[0], adreno)
        self.assertEqual(self.order(saver=True)[0], self.cpu)
        self.busy.return_value = 90
        self.assertEqual(self.order()[0], self.cpu)
        self.assertEqual(self.order('performance')[0], adreno)

    def test_profile_fails_closed(self):
        path = self.root/'profile'
        self.trial(self.npu, 1)
        policy.save(path, json.dumps(self.rows))
        self.assertEqual(policy.results(path, self.devices), self.rows)
        self.assertFalse(policy.results(path, self.devices[1:]))
        for invalid in (dict(startup=-1), dict(warm_total=float('nan')), dict(ram_mib='500'),
                        dict(launch=['bad']), dict(cold_first=20)):
            with patch.dict(self.rows[self.npu.id], invalid):
                policy.save(path, json.dumps(self.rows))
                self.assertFalse(policy.results(path, self.devices))
        policy.save(path, 'ryzen:test')
        self.assertFalse(policy.results(path, self.devices))
        policy.save(path, ' ' * 65537 + json.dumps(self.rows))
        self.assertFalse(policy.results(path, self.devices))


if __name__ == '__main__':
    unittest.main()
