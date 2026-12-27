# Waft

Waft shows how hot your Mac is and lets you decide how fast its fans run.

At its centre is a 3D model of your own Mac. Spin it, watch air move through it at the speed your fans are really turning, and zoom in to see each part's temperature.

- **System** leaves the fans to macOS.
- **Smart** follows a curve you draw: this temperature, that speed.
- **Manual** holds the speed you set.
- **Max** is full speed.

Temperatures and fan speeds are also in the menu bar. Fanless Macs get everything except the fan controls.

![A 3D MacBook Pro with air moving through it](docs/outside.png)
![The same Mac opened up, with a temperature on each part](docs/inside.png)

## Install

You need a Mac with Apple silicon and macOS 26 or later. You don't need Xcode, just Apple's free command line tools (`xcode-select --install`).

```
git clone <this repository's address>
cd Waft
make install
```

This builds Waft on your Mac and puts it in your Applications folder. `make uninstall` removes everything again.

If you download a ready-made copy instead, macOS will warn that it can't check it for malicious software, because Waft isn't signed with a paid Apple developer account. Building it yourself avoids the warning.

## Is it safe to control the fans?

macOS lets only an administrator change fan speeds, so the first time you pick Smart, Manual or Max, Waft asks for your password and installs a small helper. After each update it asks again.

The helper can do two things: set fan speeds, and give the fans back to macOS. It also:

- listens only to the exact copy of Waft you approved
- never goes outside the range your Mac reports for its fans
- runs the fans at full speed if the chip reaches 95 °C, until it cools to 85 °C
- gives the fans back when Waft quits, crashes or stops responding for 10 seconds, and when your Mac sleeps
- steps aside if another app is controlling the fans

Apple doesn't document how to control fans, so a macOS update could break this. If a change doesn't work, Waft tells you and macOS stays in control.

Waft never connects to the internet.

## Which Macs have been tested?

There's a 3D model for every Apple silicon Mac, with outside dimensions from Apple's specifications. **The insides are simplified**: they show what the parts are and how air moves, not their exact shape or place.

Fan control follows published research for each chip, but so far it has been developed on one Mac, a 16-inch MacBook Pro with M1 Max. If you have another, [your report helps](CONTRIBUTING.md#tell-us-how-your-mac-does).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Adding or correcting a Mac means editing one JSON file.

Waft is available under the [MIT licence](LICENSE) and builds on [other people's work](THIRD_PARTY.md). It isn't affiliated with Apple.
