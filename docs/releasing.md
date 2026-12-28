# Releasing

1. Change `CFBundleShortVersionString` and `CFBundleVersion` in `Support/Info.plist`. The second is a plain number that goes up every time.
2. Describe what changed in `CHANGELOG.md`, under a heading with the new version.
3. Commit, tag and push:

   ```
   git tag v0.9.1
   git push origin main v0.9.1
   ```

GitHub then runs the tests, builds `Waft.dmg` with its checksum, and makes a **draft** release. Download the disk image from the draft, install Waft from it, and publish it.

- **Leave "Set as a pre-release" off**, even for a beta. Waft's update check and the download link only see normal releases.
- `make release` makes the same files on your own Mac.

## The icon

`Support/AppIcon.icon` holds the layers for the light, dark, clear and tinted looks. `make icon` turns them into `Support/Assets.car` with Xcode. Without Xcode, change the layers and push: the Icon run under Actions does the same, with a picture of every look. Download its result, look at the pictures, and copy `Assets.car` to `Support`.

## With a paid Apple developer account

macOS then opens Waft without a warning. Nobody has been able to try this part yet. Add these secrets to the repository, and the release workflow does the rest:

| Secret | What it is |
|---|---|
| `CERTIFICATE` | Your "Developer ID Application" certificate with its key, as a .p12 file in Base64 |
| `CERTIFICATE_PASSWORD` | The password of that file |
| `NOTARY_KEY` | The text of an App Store Connect API key (.p8) |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | The two IDs shown beside that key |

Then remove the warning steps from the README.
