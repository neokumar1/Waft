# Security

Waft includes a small helper that runs as root, because macOS lets nobody else change fan speeds. If you find a way to misuse it, please tell us before anyone else knows.

**[Report it privately](https://github.com/neokumar1/Waft/security/advisories/new).** Only the maintainer sees it and will answer you there. If you'd like credit in the release notes, say so.

Only the newest version gets fixes.

## What the helper may do

It can set fan speeds, give the fans back to macOS, and say who has them. It takes no other commands and never uses the network.

- **Who it listens to:** only the exact build of Waft that installed it. macOS checks this for every connection, by code hash.
- **How it's installed:** you type an administrator's password into macOS's own dialog. The install script copies Waft into a folder only root can open, checks that copy, and installs the helper from there.
- **What it writes to the hardware:** fan mode, fan speed and one unlock switch. Speeds always stay inside the range the Mac reports.
- **When it stops:** 30 seconds after Waft has finished with it.

The rules are in [`Sources/FanControl`](Sources/FanControl) and [`HelperInstaller.swift`](Sources/Waft/Fans/HelperInstaller.swift), each with tests.

## What Waft can't promise

- **Waft has no paid Apple signature.** macOS can't tell you who made your copy, so get it from this page or build it yourself. For a download, you can check that GitHub built it from this source:

  ```
  gh attestation verify Waft.dmg --repo neokumar1/Waft
  ```

- **An app you approve is trusted.** If someone could already replace Waft on your Mac before you typed your password, the replacement would be what you approve.
- **Dragging Waft to the Trash leaves the helper behind.** Without Waft it does nothing: it starts with your Mac, sees that nobody needs it, and stops. To remove it too, press Remove… in Waft's settings first, or run `make uninstall`.
