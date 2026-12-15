# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic accounts, service routing and mount filtering. No credentials."""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

import goa_control as control
from eds import Goa, sources, Conflict

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "desktop"))
from drives import locations


class Routing(unittest.TestCase):
    def test_account(self):
        obj = Goa.ObjectSkeleton.new("/org/gnome/OnlineAccounts/Accounts/test")
        account = Goa.AccountSkeleton.new()
        account.props.id = "fixture"
        account.props.identity = "tester@example.invalid"
        obj.set_account(account)
        obj.set_mail(Goa.MailSkeleton.new())
        self.assertEqual(control.enabled(obj), ["mail"])
        backend = control.Evolution(obj, {}, None)
        account.props.mail_disabled = True
        with patch.object(control, "profiles", return_value={"fixture": obj}):
            with self.assertRaises(Conflict):
                backend.pull("mail")
        with patch.object(control, "profiles", return_value={}):
            with self.assertRaises(Conflict):
                backend.pull("mail")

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


if __name__ == "__main__":
    unittest.main()
