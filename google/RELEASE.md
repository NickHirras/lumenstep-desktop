# Optional direct Google API registration

Standard releases use GOA. Skip this checklist for normal builds. The GitHub workflow needs no Google secrets.

The production project is [lumenstep-desktop](https://console.cloud.google.com/auth/overview?project=lumenstep-desktop). Use [lumenstep-desktop-dev](https://console.cloud.google.com/auth/overview?project=lumenstep-desktop-dev) for testing. Both need Gmail, People and Google Calendar APIs. Keep billing off for the Standard Tier and monitor project quotas. A shared registration gives each user a separate Google grant. Quota exhaustion can throttle the entire project.

## Drive registration

To test Drive alone, enable the Google Drive API in the development project, add your test account to the consent audience and create a Desktop app client. Store its downloaded JSON outside the checkout at `~/.config/lumenstep/google-client.json` with permissions `0600`. Select Drive in Online Accounts. The mount requires the [restricted full Drive scope](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) to access existing folders and files. Include that scope in verification before distributing a registered build with Drive. Sign-in is separate from other services and uses rclone’s loopback redirect.

## Google Console steps

1. [Google requires manual registration](https://developers.google.com/identity/protocols/oauth2/resources/best-practices). Configure external branding, support and developer contacts, the verified domain `lumenstep.org`, the homepage and the privacy policy at `https://lumenstep.org/privacy/`. Review the policy and publish the site changes before submitting those URLs. Confirm site ownership with the project owner in Search Console.
2. Configure the [data access](https://console.cloud.google.com/auth/scopes?project=lumenstep-desktop) required by the app. Select `openid`, `https://www.googleapis.com/auth/userinfo.email`, `https://www.googleapis.com/auth/gmail.modify`, `https://www.googleapis.com/auth/calendar.events` and `https://www.googleapis.com/auth/contacts`. Explain each use, document local storage and sharing, and provide a demonstration of sign-in, each permission and disconnection. Complete Google's [restricted scope review](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) before general distribution. Testing mode is for nominated test users.
3. Create a [Desktop app](https://console.cloud.google.com/auth/clients?project=lumenstep-desktop) named LumenStep Desktop. Download the JSON to an owner-only location outside the checkout. Keep web clients, signing keys, user grants and service accounts out of the package.

## Local signing machine

```sh
client="$HOME/.config/lumenstep-release/google-client.json"
install -d -m 700 "$(dirname "$client")"
install -m 600 /path/to/download.json "$client"
python3 -I google/release-client.py check "$client"
python3 -I google/release-client.py upload "$client"
LUMEN_GOOGLE_CLIENT_FILE="$client" ./lumen packages both
```

The upload command passes only the production Desktop registration to `gh secret set` over stdin in the `google-release` GitHub environment, restricted to the main branch. No workflow is required. GitHub secrets cannot be downloaded back through the CLI. Keep the private local original for release builds. The Debian Actions workflow never reads this environment. Continue using the existing local archive signing process. Never put an archive signing key in a client package.

The package builder accepts only the designated production project and client ID prefix. It passes the registration through a pipe to the final offline packaging container. Only the project ID, desktop client ID and its SDK-required client secret are included. Anyone can extract those desktop fields. Google [treats desktop clients as public](https://developers.google.com/identity/protocols/oauth2/native-app). PKCE protects authorization codes. It cannot stop a different program from presenting the same client ID. Track abuse and plan for replacement builds if the registration changes.

Without `LUMEN_GOOGLE_CLIENT_FILE`, builds omit the registration and the desktop metapackage depends on lumenstep-accounts without requiring lumenstep-google. Never publish two different builds under the same Debian version. Bump the release version before publishing. Check the registered build in an isolated test login before signing. Use `python3 -B google/test_release.py` to test validation and mocked upload. Run `bash google/installed-test` only in a disposable offline Debian container with both accounts and google packages installed.
