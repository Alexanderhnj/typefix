# Releasing Typefix

Releases are signed with the maintainer's Developer ID, notarized by Apple, and published as GitHub Releases.
The app updates itself with [Sparkle](https://sparkle-project.org): every release carries an `appcast.xml`, and
the app reads the one on the latest release
(`https://github.com/Alexanderhnj/typefix/releases/latest/download/appcast.xml`). An update installs only if its
EdDSA signature matches the public key built into the app, so the update key matters as much as the certificate.

`scripts/release.sh` does the whole build. CI runs it when a `v*` tag is pushed (`.github/workflows/release.yml`),
and it runs the same way on a Mac.

## One-time setup

You need a paid Apple Developer Program membership, and the Account Holder role to create a Developer ID
certificate. The team ID in `app/project.yml` (`DEVELOPMENT_TEAM`) must be that membership's team.

### 1. Developer ID certificate

1. Xcode > Settings > Accounts, pick the team, **Manage Certificates…**, **+**, **Developer ID Application**.
2. For CI: in Keychain Access, under **My Certificates**, right-click "Developer ID Application: …", **Export…**,
   save as `.p12` with a strong password. Then `base64 -i DeveloperID.p12 | pbcopy` gives the
   `DEVELOPER_ID_P12` secret, and the password is `DEVELOPER_ID_P12_PASSWORD`. Delete the `.p12` afterwards, or
   keep it somewhere safe and offline.

### 2. Notarization key

1. [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) > Users and Access >
   Integrations > App Store Connect API > Team Keys, **+**, name it "Typefix notarization", role **Developer**.
2. Download the `.p8` (it can be downloaded only once). Note the **Key ID** and the **Issuer ID** shown above
   the list.
3. For CI: `base64 -i AuthKey_XXXX.p8 | pbcopy` gives `NOTARY_KEY_P8`, plus `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID`.
4. For releases from the Mac, save it once as a keychain profile:
   `xcrun notarytool store-credentials typefix-notary --key AuthKey_XXXX.p8 --key-id <Key ID> --issuer <Issuer ID>`

### 3. Sparkle update key

Sparkle's tools come with the package, after any build of the app:

```bash
BIN=$(find ~/Developer/typefix-build -path '*artifacts/sparkle/Sparkle/bin' -type d | head -n1)
"$BIN/generate_keys"            # makes the key in the login keychain and prints the public key
"$BIN/generate_keys" -x sparkle-private-key.txt   # exports the private key, for CI
```

1. Put the printed public key in `app/project.yml` (`SUPublicEDKey`) and in `app/Typefix/Info.plist`, and commit
   it. A build with an empty key has updates switched off, which is what builds from source get.
2. The contents of `sparkle-private-key.txt` are the `SPARKLE_PRIVATE_KEY` secret. Then delete the file.
3. **Back the key up** (the login keychain item "Private key for signing Sparkle updates", or the exported
   file in a password manager). If it is lost, installed copies can never update again.

### 4. GitHub secrets

Add the six secrets under the repository's Settings > Secrets and variables > Actions, or with `gh`:

```bash
gh secret set DEVELOPER_ID_P12 < DeveloperID.p12.base64
gh secret set DEVELOPER_ID_P12_PASSWORD
gh secret set NOTARY_KEY_P8 < AuthKey.p8.base64
gh secret set NOTARY_KEY_ID
gh secret set NOTARY_ISSUER_ID
gh secret set SPARKLE_PRIVATE_KEY < sparkle-private-key.txt
```

## Every release

1. Write the notes in `docs/releases/v<version>.md` (they become the GitHub release text and the text in the
   update window) and merge them to `main`.
2. Tag `main` and push the tag: `git tag v1.0.1 && git push origin v1.0.1`.
3. The Release workflow builds, signs, notarizes and creates a **draft** release with `Typefix.dmg`,
   `Typefix.zip`, `appcast.xml` and `SHA256SUMS.txt`. Download the DMG, open it on a Mac, check it.
4. Publish the draft. Only then do the download link and the update feed point to it, so installed copies find
   the update at their next check (once a day).

The DMG's window (background and icon places) comes from `scripts/dmg`. `docs/images/src/dmg.html` is the source of
the background, and `scripts/dmg/layout.py` writes the layout.

The version comes from the tag, and the build number Sparkle compares is the commit count of the tagged commit,
so tag only commits on `main`.

### Without CI

On a Mac with the certificate, the notary profile and the Sparkle key in the keychain:

```bash
NOTARY_PROFILE=typefix-notary scripts/release.sh 1.0.1
gh release create v1.0.1 dist/Typefix.zip dist/Typefix.dmg dist/appcast.xml dist/SHA256SUMS.txt \
  --draft --title "Typefix 1.0.1" --notes-file docs/releases/v1.0.1.md
```

`SKIP_NOTARIZE=1` builds and signs without notarizing, to check the signing quickly.
