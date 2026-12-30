# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise configuration and lifecycle without using the machine's firewall."""

import re
import tempfile
import unittest
from pathlib import Path

import engine
import service


HOME = "749db55e-434f-4313-ab3f-0739a67d861b"
PUBLIC = "749db55e-434f-4313-ab3f-0739a67d861c"


class TestKernel:
    def __init__(self):
        self.table = None
        self.foreign = False
        self.batches = []
        self.fail_next_replacement = False

    def apply(self, batch):
        if not batch.strip():
            return
        if "create table" in batch and self.fail_next_replacement:
            self.fail_next_replacement = False
            raise engine.FirewallError("Test kernel rejected the transaction.")
        self.batches.append(batch)
        if batch.startswith("delete table"):
            self.table = None
        comment = re.search(r'  comment "([^"]+)"', batch)
        if comment:
            self.table = dict(name=engine.TABLE, family="inet", handle=len(self.batches),
                              comment=comment.group(1))

    def read(self):
        items = [{"table": self.table}] if self.table else []
        if self.foreign:
            items.append(dict(chain=dict(family="inet", table="test_policy", name="input",
                                         type="filter", hook="input", policy="drop")))
        return engine.KernelState(items)


class ServiceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.kernel = TestKernel()
        self.clock = 20
        self.wall = 100
        self.home = engine.Network(HOME, "Test home", "test0", 12)
        self.links = [self.home]
        self.network_calls = 0
        self.service = service.Service(root / "run", root / "var", root / "default",
                                       nft=self.kernel, network=self.network,
                                       boot_clock=lambda: self.clock, wall_clock=lambda: self.wall)

    def network(self, excluded):
        self.network_calls += 1
        links = [link for link in self.links if link.interface not in excluded]
        return (links[0] if links else None), links

    def change(self, op, **fields):
        return self.service.change(request={"op": op, **fields})

    def enable(self):
        candidate = self.change("enable")
        self.assertTrue(candidate["enabled"])
        self.assertTrue(candidate["pending"])
        return self.change("confirm", id=candidate["pendingId"])

    def add(self, **fields):
        rule = dict(proto="tcp", action="allow", direction="in", port=3000, scope="all",
                    minutes=0, label="Test Sharing")
        return self.change("add", **(rule | fields))

    def test_default_enable_and_owner_opt_out_survive_restart(self):
        self.assertFalse(self.service.change(startup=True)["enabled"])
        self.service.default_on.touch()
        state = self.service.change(startup=True)
        self.assertTrue(state["enabled"])
        self.assertFalse(state["pending"])
        self.assertFalse(self.change("disable")["enabled"])
        self.assertFalse(self.service.change(startup=True)["enabled"])

    def test_pending_rollback_uses_boot_clock_and_removes_journal_entry(self):
        state = self.change("enable")
        self.assertTrue(state["pending"])
        token = state["pendingId"]
        self.assertTrue(self.change("confirm", id="stale")["error"])
        self.wall -= 1000
        self.clock += service.CONFIRM_SECONDS + 1
        state = self.service.change()
        self.assertFalse(state["pending"])
        self.assertFalse(state["enabled"])
        self.assertIn("restored", state["events"][0])
        self.assertNotIn("pending", self.service.runtime_state())
        self.assertTrue(self.change("undo", id=token)["error"])

    def test_temporary_sharing_removal_does_not_reopen_on_undo(self):
        self.enable()
        allowed = self.add(minutes=1)["rules"][0]
        state = self.add(action="block", port=5000)
        self.assertTrue(state["pending"])
        removed = self.change("remove", id=allowed["id"])
        self.assertEqual(state["pendingId"], removed["pendingId"])
        undone = self.change("undo", id=removed["pendingId"])
        self.assertEqual([], undone["rules"])
        self.assertEqual([], self.service.config()["rules"])

    def test_unapplied_sharing_removal_preserves_saved_policy(self):
        self.enable()
        sharing = self.add(minutes=1)["rules"][0]
        pending = self.add(action="block", port=5000)["pendingId"]
        self.kernel.fail_next_replacement = True
        self.assertTrue(self.change("remove", id=sharing["id"])["error"])
        result = self.change("undo", id=pending)
        self.assertEqual([sharing], result["rules"])

    def test_profile_scopes_are_revoked_before_switch(self):
        self.enable()
        profile = self.change("profile", uuid=HOME, profile="home")
        self.change("confirm", id=profile["pendingId"])
        self.add(scope="home")
        self.assertIn('12 . "test0"', self.kernel.batches[-1])
        self.service.change(event=("pre-up", "test1"))
        self.assertIn('12 . "test0"', self.kernel.batches[-1])
        self.service.change(event=("pre-down", "test0"))
        self.assertEqual(f"flush set inet {engine.TABLE} home", self.kernel.batches[-1])
        self.links = [engine.Network(PUBLIC, "Test public", "test0", 12)]
        state = self.service.change(event=("up", "test0"))
        self.assertEqual("public", state["profile"])
        self.assertFalse(state["rules"][0]["active"])
        self.assertTrue(self.add(scope="network", uuid=HOME)["error"])

    def test_stop_restores_previous_policy(self):
        self.assertTrue(self.change("enable")["pending"])
        self.service.cancel_pending()
        self.assertIsNone(self.kernel.table)
        self.assertFalse(self.service.change()["pending"])

    def test_foreign_firewall_is_preserved_and_reported(self):
        self.kernel.foreign = True
        self.assertTrue(self.change("enable")["error"])
        self.assertFalse(self.kernel.batches)
        self.kernel.foreign = False
        self.enable()
        before = self.kernel.table
        self.kernel.foreign = True
        self.assertEqual("conflict", self.service.change()["mode"])
        self.assertEqual(before, self.kernel.table)
        self.service.remove_owned()
        self.assertTrue(self.kernel.foreign)

    def test_forward_block_is_an_opt_in_and_rolls_back(self):
        self.enable()
        self.assertNotIn("hook forward", self.kernel.batches[-1])
        state = self.add(action="block", direction="forward", scope="network", uuid=HOME)
        self.assertTrue(state["pending"])
        self.assertTrue(state["rules"][0]["active"])
        self.assertIn("hook forward", self.kernel.batches[-1])
        self.assertEqual([], self.service.config()["rules"])
        self.clock += service.CONFIRM_SECONDS + 1
        state = self.service.change()
        self.assertFalse(state["pending"])
        self.assertEqual([], state["rules"])
        self.assertNotIn("hook forward", self.kernel.batches[-1])

    def test_forward_exception_removal_requires_confirmation(self):
        self.enable()
        state = self.add(action="block", direction="forward")
        self.change("confirm", id=state["pendingId"])
        state = self.add(direction="forward", peer="192.0.2.9")
        self.assertFalse(state["pending"])
        exception = next(rule for rule in state["rules"] if rule["action"] == "allow")
        state = self.change("remove", id=exception["id"])
        self.assertTrue(state["pending"])
        self.assertEqual(1, len(state["rules"]))
        state = self.change("undo", id=state["pendingId"])
        self.assertEqual(exception, state["rules"][-1])

    def test_snapshot_is_unchanged_without_visible_activity(self):
        self.service.change()
        path = self.service.runtime / "status.json"
        previous = path.stat()
        self.service.change()
        self.assertEqual(previous.st_ino, path.stat().st_ino)

    def test_stale_status_cannot_be_reported_without_daemon(self):
        self.enable()
        self.assertFalse(service.daemon_running(self.service.runtime))
        self.assertTrue(service.read_json(self.service.runtime / "status.json")["enabled"])


class EngineTests(unittest.TestCase):
    def test_policy_input_is_typed(self):
        request = dict(action="allow", direction="in", proto="tcp", port=80, label="🍀")
        with self.assertRaises(engine.FirewallError):
            engine.rule_fields(dict(request, peer="10.0.0.1; flush ruleset"))
        with self.assertRaises(engine.FirewallError):
            engine.rule_fields(dict(request, port=True))
        self.assertEqual("2001:db8::/64",
                         engine.rule_fields(dict(request, peer="2001:db8::1/64"))["peer"])

    def test_active_connection_requires_current_managed_device(self):
        settings = engine.NM
        device = engine.NM_PATH + "/Devices/1"
        active = engine.NM_PATH + "/ActiveConnection/1"
        objects = {
            engine.NM_PATH: {settings: {"ActiveConnections": [active], "PrimaryConnection": active}},
            active: {settings + ".Connection.Active": {
                "State": 2, "Uuid": HOME, "Id": "Home\nLAN", "Devices": [device],
            }},
            device: {settings + ".Device": {
                "ActiveConnection": active, "Managed": True, "State": 100, "IpInterface": "eth0",
            }},
        }
        network, links = engine.connected_networks(objects, interface_index=lambda _: 3)
        self.assertEqual(network, engine.Network(HOME, "HomeLAN", "eth0", 3))
        self.assertEqual([network], links)
        objects[device][settings + ".Device"]["ActiveConnection"] = "/"
        self.assertEqual((None, []), engine.connected_networks(objects, interface_index=lambda _: 3))

    def test_foreign_forward_hook_is_ignored(self):
        forward = dict(chain=dict(family="inet", table="libvirt", name="forward",
                                  type="filter", hook="forward", policy="drop"))
        host = dict(chain=dict(family="inet", table="libvirt", name="input",
                               type="filter", hook="input", policy="accept"))
        state = engine.KernelState([forward, host])
        self.assertFalse(state.foreign)

    def test_forward_chain_matches_translated_destination_and_incoming_network(self):
        common = dict(direction="forward", proto="tcp", port=8080)
        block = engine.new_rule(dict(common, action="block"), 0, 0)
        allow = engine.new_rule(dict(common, action="allow", peer="2001:db8::9",
                                     scope="network", uuid=HOME), 0, 0)
        batch = engine.render_table(dict(rules=[block, allow], profiles={}), [], 0)
        self.assertIn("hook forward priority filter + 10; policy accept", batch)
        scope = engine.scope_key(allow)
        allow_rule = f"meta iif . meta iifname @{scope} ip6 daddr 2001:db8::9 tcp dport 8080 accept"
        block_rule = "tcp dport 8080 jump denied_forward"
        self.assertLess(batch.index(allow_rule), batch.index(block_rule))


if __name__ == "__main__":
    unittest.main()
