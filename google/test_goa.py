# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic accounts, service routing and mount filtering. No credentials."""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

import eds
import profiles
from eds import Goa, contact_vcard, sources

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "desktop"))
from drives import locations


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
