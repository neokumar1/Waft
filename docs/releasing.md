# Releasing

1. Change `CFBundleShortVersionString` and `CFBundleVersion` in `Support/Info.plist`. The second is a plain number that goes up every time. Change `CFBundleShortVersionString` in `Support/Helper.plist` too: the helper refuses anything older than itself.
2. Describe what changed in `CHANGELOG.md`, under a heading with the new version.
3. Commit, tag and push:

   ```
   git tag v1.0.1
   git push origin main v1.0.1
   ```

GitHub then runs the tests, builds `Waft.dmg` with its checksum, and makes a **draft** release. Download the disk image from the draft, install Waft from it, and publish it.

- **Rehearse it first** if you've changed the certificate or how Waft is built: under Actions, choose Release and **Run workflow**. It does everything except the draft and the proof of where Waft was built, so a mistake shows before there's a public tag.
- **Leave "Set as a pre-release" off**, even for a beta. Waft's update check and the download link only see normal releases.
- `make release` makes the same files on your own Mac.

### Before the first one

The order matters, because some links and promises only work once the project is public:

1. Back up Waft's certificate and store it as a secret in the repository's settings, as described [below](#wafts-certificate). Never commit it as a file: everyone could read it as soon as the project is public. Without it, GitHub makes no release.
2. Merge everything into `main`.
3. Rehearse the release, as described above.
4. Make the repository public. GitHub can only prove where a download was built if everyone can see the source, and `SECURITY.md` tells people to check that.
5. Turn on **Private vulnerability reporting** in the repository's security settings. `SECURITY.md` links to it.
6. Tag, test the draft and publish it. Until then, the download link in the README leads nowhere, so tell people about Waft afterwards.

## The icon

`Support/AppIcon.icon` holds the layers for the light, dark, clear and tinted looks. `make icon` turns them into `Support/Assets.car` with Xcode. Without Xcode, change the layers and push: the Icon run under Actions does the same, with a picture of every look. Download its result, look at the pictures, and copy `Assets.car` to `Support`.

## Waft's certificate

Waft signs itself with a certificate of its own, so that the fan helper recognises the next version and nobody has to type a password again. `scripts/certificate.sh` made it, and `scripts/bundle.sh` uses it if it's in your keychain. Without it you can still build Waft, but its helper then only trusts that one build.

- **Keep the key safe.** Whoever has it can run programs as root on every Mac with Waft. To back it up, find **Waft** under **My Certificates** in Keychain Access, export it with a long password, and keep the file somewhere other than your Mac.
- **If it's lost**, make a new one. Everyone then types their password once more after the next update.
- **If someone else gets it**, make a new one at once, release a version with it, and tell people to press **Remove…** next to the fan helper before they update.
- **For releases made by GitHub**, add the exported file in Base64 as the secret `CERTIFICATE` and its password as `CERTIFICATE_PASSWORD`. GitHub's command line tool does that, and asks for the password without showing it:

  ```
  base64 -i Waft.p12 | gh secret set CERTIFICATE
  gh secret set CERTIFICATE_PASSWORD
  ```

  Without them GitHub stops and makes no release. `make release` on your own Mac then still works.

## With a paid Apple developer account

macOS then opens Waft without a warning and should offer Touch ID when it installs the helper. Nobody has been able to try this part yet. Put the new certificate's fingerprint in `SECURITY.md`, because the release workflow compares it. Then add these secrets to the repository, and the workflow does the rest:

| Secret | What it is |
|---|---|
| `CERTIFICATE` | Your "Developer ID Application" certificate with its key, as a .p12 file in Base64 |
| `CERTIFICATE_PASSWORD` | The password of that file |
| `NOTARY_KEY` | The text of an App Store Connect API key (.p8) |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | The two IDs shown beside that key |

Then remove the warning steps from the README.
