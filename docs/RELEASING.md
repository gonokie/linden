# Releasing Linden

Releases are built, signed, notarized and published by
`.github/workflows/release.yml` when a version tag is pushed. Nobody signs
on their own Mac.

## One-time setup (maintainer)

1. **Developer ID certificate.** In Xcode: Settings → Accounts → the team →
   Manage Certificates → **+** → *Developer ID Application*. Export it from
   Keychain Access (the certificate with its private key) as a `.p12` with a
   strong password.
2. **Notarization key.** In App Store Connect: Users and Access →
   Integrations → App Store Connect API → create a key with the *Developer*
   role. Note the Issuer ID and Key ID and download the `.p8` (it can be
   downloaded only once).
3. **GitHub environment.** Repository Settings → Environments → **New
   environment** named `release`. Under *Deployment protection rules*, turn
   on *Required reviewers* (the maintainer) and limit deployments to tags
   matching `v*`. Add these environment secrets:

   | Secret | Value |
   | --- | --- |
   | `DEVELOPER_ID_P12` | `base64 -i DeveloperID.p12` |
   | `DEVELOPER_ID_P12_PASSWORD` | the `.p12` password |
   | `NOTARY_KEY_P8` | `base64 -i AuthKey_XXXXXXXXXX.p8` |
   | `NOTARY_KEY_ID` | the Key ID |
   | `NOTARY_ISSUER_ID` | the Issuer ID |

   Then delete the exported `.p12` and `.p8` files from your Mac, or keep
   them only in a password manager.

## Making a release

1. Make sure `main` is green and has what you want to ship.
2. Tag the commit on `main` and push the tag:

   ```sh
   git switch main && git pull
   git tag -a v0.1.0 -m "Linden 0.1.0"
   git push origin v0.1.0
   ```

3. Approve the *Release* run when GitHub asks. It runs the tests, builds a
   universal `Linden.app` (with the `linden` tool in
   `Contents/Helpers`), signs it with the hardened runtime and no
   entitlements, notarizes and staples `Linden-0.1.0.dmg`, and publishes it
   with its SHA-256 as a GitHub release with generated notes.
4. Edit the release notes if needed.

## Trying a build locally

```sh
VERSION=0.1.0 scripts/package.sh
```

Without `SIGN_IDENTITY` the app is signed ad hoc, which runs on your own Mac
only. CI's *Release build* check runs the same script on every pull request.

## Icon and screenshots

- `scripts/make-icon.sh` redraws the icon from
  `packaging/icon/make-icon.swift` and writes `packaging/icon/Linden.icns`
  (put in the app by `scripts/package.sh`) and `docs/images/icon.png`.
- `scripts/screenshots.sh` makes the README screenshots in `docs/images`
  from a made-up demo folder in `/Users/Shared/Linden Demo`, which it
  deletes afterwards, so no real file names appear. It needs Screen
  Recording permission for the terminal, and Apple Intelligence for the
  Suggestions page. Refresh the screenshots when the window changes.

## What the app is allowed to do

- Bundle identifier: `dev.gonokie.linden`.
- No entitlements at all: `scripts/package.sh` fails if the signed app has
  any, and `scripts/policy.sh` refuses network entitlements in the repo.
- Not sandboxed yet. Adopting the App Sandbox (with folder access granted
  through the open panel and security-scoped bookmarks) is planned
  separately.
