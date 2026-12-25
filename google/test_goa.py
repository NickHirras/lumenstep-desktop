# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic accounts, service routing and mount filtering. No credentials."""
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

import eds
import profiles
from eds import Goa, contact_vcard, sources

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "desktop"))
import drives
from drives import image_file, locations, volumes


class Routing(unittest.TestCase):
    def test_account(self):
        obj = Goa.ObjectSkeleton.new("/org/gnome/OnlineAccounts/Accounts/test")
        account = Goa.AccountSkeleton.new()
        account.props.id = "fixture"
        account.props.identity = account.props.presentation_identity = "tester@example.invalid"
        account.props.provider_type = "google"
        obj.set_account(account)
        obj.set_mail(Goa.MailSkeleton.new())
        with patch.object(Goa.Client, "new_sync") as client:
            client.return_value.get_accounts.return_value = [obj]
            key, = profiles.accounts({"servers": {}, "disabled": {}})
            self.assertEqual(profiles.accounts({"servers": {}, "disabled": {}})[key][0]["enabled"], ["mail"])
            account.props.mail_disabled = True
            self.assertEqual(profiles.accounts({"servers": {}, "disabled": {}})[key][0]["enabled"], [])

    def test_selection(self):
        registry = Mock()
        registry.list_enabled.return_value = ["local", "other", "my-book"]
        registry.find_extension.side_effect = [None] + [
            NS(get_extension=lambda _, key=key: NS(get_account_id=lambda: key))
            for key in ("b", "a")]
        self.assertEqual(list(sources(registry, "a", "address-book")), ["my-book"])

    def test_mounts(self):
        def mount(path, scheme="google-drive"):
            root = NS(get_path=lambda: path, has_uri_scheme=lambda s: s == scheme,
                      get_uri=lambda: scheme + "://fixture/")
            return NS(get_root=lambda: root, get_name=lambda: "Fixture")
        path = "/runtime/gvfs/google-drive:host=fixture"
        mounts = [mount(None), mount(path, "smb"), mount("/outside/google-drive:x"),
                  mount(path), mount(path + "2")]
        result = locations(mounts, Path("/runtime/gvfs"))
        self.assertEqual([item["path"] for item in result.values()], [path, path + "2"])

    def test_volumes(self):
        def mount(name, path, scheme="file", eject=False, stop=False, unmount=True, shadowed=False, device="/dev/sdz", node=None):
            root = NS(get_path=lambda: path, has_uri_scheme=lambda s: s == scheme)
            drive = NS(can_stop=lambda: stop, get_identifier=lambda kind: device)
            volume = NS(get_identifier=lambda kind: node) if node else None
            return NS(get_root=lambda: root, get_name=lambda: name, is_shadowed=lambda: shadowed, get_volume=lambda: volume,
                      can_eject=lambda: eject, can_unmount=lambda: unmount, get_drive=lambda: drive if device else None)
        with patch.object(drives, "image_file", {"/dev/loop3p1": "/home/me/live.iso", "/dev/sdz1": None}.get):
            self.assertEqual(volumes([mount("Live", "/media/me/Live", device=None, node="/dev/loop3p1"),
                                      mount("Stick", "/media/me/Stick", eject=True, node="/dev/sdz1")]), {
                "Live": dict(path="/media/me/Live", action="unmount", image="/home/me/live.iso"),
                "Stick": dict(path="/media/me/Stick", action="eject")})
        with tempfile.TemporaryDirectory() as folder:
            backing = Path(folder) / "loop3/loop/backing_file"
            backing.parent.mkdir(parents=True)
            backing.write_text("/home/me/live.iso\n")
            for device, image in (("/dev/loop3", "/home/me/live.iso"), ("/dev/loop3p12", "/home/me/live.iso"),
                                  ("/dev/loop4", None), ("/dev/sda1", None), (None, None)):
                self.assertEqual(image_file(device, Path(folder)), image)
        result = volumes([
            mount("Stick", "/media/me/Stick", stop=True), mount("Disc", "/media/me/Disc", eject=True, stop=True),
            mount("Share", "/media/me/Share", device=None), mount("Trash", "/media/me/Trash"),
            mount("Stick", "/media/me/Stick1"), mount("Taken", "/media/me/Taken"),
            mount("Root", "/"), mount("Cloud", "/runtime/gvfs/x", "google-drive"),
            mount("Hidden", "/media/me/Hidden", shadowed=True), mount("Fixed", "/srv", unmount=False),
        ], {"Taken": {}})
        self.assertEqual(result, {
            "Stick": dict(path="/media/me/Stick", action="stop", device="/dev/sdz"),
            "Disc": dict(path="/media/me/Disc", action="eject"),
            "Share": dict(path="/media/me/Share", action="unmount"),
            "Trash (2)": dict(path="/media/me/Trash", action="unmount"),
            "Stick (2)": dict(path="/media/me/Stick1", action="unmount"),
            "Taken (2)": dict(path="/media/me/Taken", action="unmount"),
        })

    def test_contact_vcard_compat(self):
        old_card = Mock()
        old_card.to_string.return_value = "BEGIN:VCARD\nREV:1\nEND:VCARD"
        with patch.object(eds, "B", NS(VCardFormat=lambda n: ("fmt", n))):
            self.assertIn("REV:1", contact_vcard(old_card))
        old_card.to_string.assert_called_once_with(("fmt", 1))

        new_card = Mock()
        new_card.to_string.return_value = "BEGIN:VCARD\nREV:2\nEND:VCARD"
        with patch.object(eds, "B", NS()):
            self.assertIn("REV:2", contact_vcard(new_card))
        new_card.to_string.assert_called_once_with()

if __name__ == "__main__":
    unittest.main()
