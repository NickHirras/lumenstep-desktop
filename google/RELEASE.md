# LumenStep's registration with Google

Standard releases have no registration with Google and need none: skip this checklist for normal builds. The GitHub workflow needs no Google secrets. A build without the registration [does not offer Drive](README.md#drive-and-large-folders), and loses nothing else.

## The decision: Drive only

**The registration is for Drive, and for nothing else** (decided 2026-12-26). It asks Google for one scope, `https://www.googleapis.com/auth/drive`, to show a person's Google Drive as a folder in Files. So:

- **The Drive scope is the only one to verify.** It is the only scope under Data access, the only one with a written reason and the only one the video shows.
- **The Google Drive API is the only API to enable** in the project.
- **Mail, calendar and contacts need nothing of LumenStep's.** They sign in through GNOME Online Accounts, with GNOME's registration, and a person finds them listed as GNOME in their Google account.
- **Add no other scope "to be safe".** Not `openid`, not the email address, not Gmail, Calendar or Contacts. Every scope asked for has to be explained, shown and verified, and Gmail's are restricted too. The sign-in learns whose Drive it is from the Drive API itself (`about.get`), under the Drive scope.

The production project is [lumenstep-desktop](https://console.cloud.google.com/auth/overview?project=lumenstep-desktop). Use [lumenstep-desktop-dev](https://console.cloud.google.com/auth/overview?project=lumenstep-desktop-dev) for testing. Keep billing off for the Standard Tier and monitor project quotas. A shared registration gives each user a separate Google grant. Quota exhaustion can throttle the entire project.

The [optional direct client](README.md#optional-direct-google-api-client) is a developer's tool and no part of this: whoever uses it makes a registration of their own, with the scopes they choose. **To settle before a registered build is published:** the registration is packaged in `lumenstep-google`, beside that client, and `lumenstep-accounts connect` falls back to the packaged registration when the developer has no file of their own. With a registration for Drive only it would ask Google for scopes the registration does not have. Ship the registration with `lumenstep-accounts`, where Drive's sign-in is, or stop the direct client from using it.

## Try Drive with a registration of your own

Enable the Google Drive API in the development project, add your test account to the consent audience and create a Desktop app client. Store its downloaded JSON outside the checkout at `~/.config/lumenstep/google-client.json` with permissions `0600`. Online Accounts then offers **Drive** for a Google account. The mount requires the [restricted full Drive scope](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) to access existing folders and files. The sign-in is LumenStep’s own loopback sign-in (`sign_in.py`), separate from the account's, and rclone only opens the Drive. See [Drive and large folders](README.md#drive-and-large-folders).

## Google Console steps

1. [Google requires manual registration](https://developers.google.com/identity/protocols/oauth2/resources/best-practices). Configure external branding, support and developer contacts, the verified domain `lumenstep.org`, the homepage and the privacy policy at `https://lumenstep.org/privacy/`. Review the policy and publish the site changes before submitting those URLs. Confirm site ownership with the project owner in Search Console.
2. Configure the [data access](https://console.cloud.google.com/auth/scopes?project=lumenstep-desktop): select `https://www.googleapis.com/auth/drive`, which is restricted, and no other scope. Explain its use, document local storage and sharing, and provide a demonstration of the sign-in, the permission and turning Drive off. Complete Google's [restricted scope review](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) before general distribution. Testing mode is for nominated test users.
3. Create a [Desktop app](https://console.cloud.google.com/auth/clients?project=lumenstep-desktop) named LumenStep Desktop. Download the JSON to an owner-only location outside the checkout. Keep web clients, signing keys, user grants and service accounts out of the package.

## What Google asks for the Drive scope

Read from Google's documentation on 2026-12-25. Check it again before starting, since these rules change. In this order:

1. **The site.** Google checks the home page and the privacy policy on `lumenstep.org`. The policy has to say what Google data LumenStep reads, how it is used, stored and shared, and carry Google's Limited Use statement. For Drive: files go between Google and the person's own computer, and nothing goes to LumenStep or anyone else. Confirm ownership of the domain in Search Console with the account that owns the project.
2. **Branding.** App name, support address, logo, home page, privacy policy, authorized domain and developer contact, for an External audience.
3. **Data access.** Add the Drive scope, and only it, and enable the Drive API, and only it, in the production project.
4. **The Desktop client**, as in step 3 above.
5. **Publishing status: In production.** In Testing only listed test users can sign in, at most 100, and each sign-in expires seven days after consent. In production but not yet verified, people see Google's unverified-app warning and there is a lifetime cap of 100 new users that Google says cannot be reset or changed.
6. **Verification.** A written reason for the scope and an unlisted YouTube video showing the sign-in, the permission page and the feature working. For restricted Drive scopes Google permits "Backup and sync: platform-specific and web apps that provide local sync or automatic backup of users' Drive files", which is what Files does. Google says a restricted scope "can potentially take several weeks". Then answer Google's questions by email.
7. **The security assessment.** Google requires a yearly assessment by an approved outside firm for apps that reach restricted data "from or through a third-party server". LumenStep keeps tokens on the person's own computer and has no server. Say so in the submission and ask to be treated as local-only. Google decides. If it is required it is the one step that costs money, and it recurs every year.
8. **Every year** Google verifies an app with restricted scopes again.

**Where it stands on 2026-12-26.** Steps 2 to 4 are done in the production project: the Drive API is on, the app is set up for an External audience with the Drive scope and no other, and the Desktop client exists. `lumenstep.org` is confirmed in Search Console with a DNS record, so no file on the website is needed for it. The app is still in Testing. Open: the privacy page of step 1, then steps 5 to 7. The registration file is the maintainer's and stays outside the checkout.

A narrower scope does not avoid this: `drive.file` sees only files the app itself made or opened, and `drive.readonly` is restricted too. Verification itself has no fee.

## Local signing machine

```sh
client="$HOME/.config/lumenstep-release/google-client.json"
install -d -m 700 "$(dirname "$client")"
install -m 600 /path/to/download.json "$client"
python3 -I google/release-client.py check "$client"
python3 -I google/release-client.py upload "$client"
LUMEN_GOOGLE_CLIENT_FILE="$client" ./lumen packages
```

The upload command passes only the production Desktop registration to `gh secret set` over stdin in the `google-release` GitHub environment, restricted to the main branch. No workflow is required. GitHub secrets cannot be downloaded back through the CLI. Keep the private local original for release builds. The Debian Actions workflow never reads this environment. Continue using the existing local archive signing process. Never put an archive signing key in a client package.

The package builder accepts only the designated production project and client ID prefix. It passes the registration through a pipe to the final offline packaging container. Only the project ID, desktop client ID and its SDK-required client secret are included. Anyone can extract those desktop fields. Google [treats desktop clients as public](https://developers.google.com/identity/protocols/oauth2/native-app). PKCE protects authorization codes. It cannot stop a different program from presenting the same client ID. Track abuse and plan for replacement builds if the registration changes.

Without `LUMEN_GOOGLE_CLIENT_FILE`, builds omit the registration, Online Accounts does not offer Drive, and the desktop metapackage depends on lumenstep-accounts without requiring lumenstep-google. Never publish two different builds under the same Debian version. Bump the release version before publishing. Check the registered build in an isolated test login before signing. Use `python3 -B google/test_release.py` to test validation and mocked upload. Run `bash google/installed-test` only in a disposable offline Debian container with both accounts and google packages installed.
