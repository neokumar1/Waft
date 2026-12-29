# Waft

See how hot your Mac is, watch the air move through it, and decide how fast its fans run.

**[Download Waft](https://github.com/neokumar1/Waft/releases/latest)** for Macs with Apple silicon and macOS 26 or later. It's free and open source. macOS will warn you the first time you open it: [here's why, and what to do](#install).

<p>
<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="docs/pictures/still-dark.webp">
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/pictures/still-light.webp">
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/tour-dark.webp">
  <img src="docs/pictures/tour-light.webp" alt="A 3D MacBook Pro turns, then opens up to show both fans, a temperature on each part, and air speeding up as the fans go to full speed.">
</picture>
</p>

At its centre is a 3D model of your own Mac. Spin it, look inside, and the air moves as fast as your fans are really turning.

- **System** leaves the fans to macOS.
- **Smart** follows a curve you draw: this temperature, that speed.
- **Manual** holds the speed you set.
- **Max** is full speed.

A few minutes after a change, Waft tells you what it was worth: "9° cooler for 2,900 rpm more". It also says when a change made no clear difference, so you can have your quiet back, and when your Mac got too busy for a fair comparison.

Rest the pointer on a part to see how busy it is, which apps are using it, or how your battery is holding up. Macs without fans get everything except the fan controls.

## In the menu bar

The temperature, the fan speed or both stay in view, and one click shows the rest. On its own there, Waft uses about 21 MB of memory and 0.2% of one CPU core on an M1 Max. The 3D view needs about 400 MB, and on a Mac with 8 GB Waft makes sure that a large window hardly needs more. It gives that back a minute after you close it, also while it runs the fans, and they don't change speed for it.

After the first time, opening Waft shows only this. Choose **Open Waft** in it, or open Waft again, to see your Mac. If you'd rather have an app that opens with your Mac and stays in the Dock, turn off **Keep Waft in the menu bar** in Settings. Waft then keeps that memory until you quit.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/menu-dark.webp">
  <img src="docs/pictures/menu-light.webp" width="320" alt="Waft's menu, with the four fan modes, both fan speeds, five temperatures and a chart of the last hour.">
</picture>
</p>

## Install

1. **Download** [Waft.dmg](https://github.com/neokumar1/Waft/releases/latest) and open it.

2. **Drag Waft onto the Applications folder.**

   <img src="docs/pictures/install-drag.webp" width="500" alt="The installer's window: Waft on the left, an arrow, and the Applications folder on the right.">

3. **Open Waft from your Applications folder.** macOS says it can't check it. Click **Done**.

4. **Tell macOS it's fine.** Open **System Settings > Privacy & Security**, scroll down to Security, click **Open Anyway** next to Waft, and enter your password. You only do this once for each version.

5. **Follow three short steps** to meet your Mac, set up fan control if you want it, and choose what the menu bar shows. When you're done, Waft offers to move the installer to the Trash.

   <picture>
     <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/welcome-dark.webp">
     <img src="docs/pictures/welcome-light.webp" width="600" alt="Waft's first step, Meet your Mac, below a 3D model of a MacBook Pro.">
   </picture>

Something looks different? [Installing Waft](docs/install.md) has the details and the usual fixes.

macOS warns you because Waft isn't signed with a paid Apple developer account, so Apple can't say who made it or whether it's safe. Only continue if you trust this page. You can check that your download was [built from this source code](SECURITY.md#what-waft-cant-promise), or build it yourself, which avoids the warning.

<details>
<summary>Build it yourself</summary>

You don't need Xcode, just Apple's free command line tools. If you don't have them, run `xcode-select --install` first.

```
git clone https://github.com/neokumar1/Waft
cd Waft
make install
```

This builds Waft on your Mac and puts it in your Applications folder.
</details>

## Is it safe to control the fans?

macOS lets only an administrator change fan speeds, so the first time you pick Smart, Manual or Max, macOS asks for your password and Waft installs a small helper. That happens once on each Mac. After an update, the helper checks that the new Waft was signed by the same people and carries on.

The helper can set fan speeds, give the fans back to macOS and make room for its own next version, and nothing else. It also:

- listens only to Waft, which macOS checks each time
- never goes outside the range your Mac reports for its fans
- runs the fans at full speed if one of the core sensors Waft shows reaches 95 °C, until they’re all below 85 °C
- gives the fans back when Waft quits, crashes or stops responding for 10 seconds, and when your Mac sleeps or someone switches to another account
- steps aside if another app is controlling the fans

Apple doesn't document how to control fans, so a macOS update could break this. If a change doesn't work, Waft tells you and macOS stays in control.

## Privacy

Waft has no account, no tracking and no server. It uses the internet only to ask GitHub for the newest version number, when you choose **Check for Updates** or turn on the daily check in Settings.

## Which Macs?

There's a 3D model for every Mac with Apple silicon. Only the Mac Pro for racks has none of its own, so Waft draws the tower instead.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/macs-dark.webp">
  <img src="docs/pictures/macs-light.webp" alt="Six of Waft's models: MacBook Air, MacBook Pro, iMac, Mac mini, Mac Studio and Mac Pro.">
</picture>
</p>

The outsides follow Apple's specifications and pictures. The insides are simplified from repair manuals and teardowns: they show what each part is and how air moves, not every detail. Where no picture shows it, Waft makes a careful guess:

| Mac | What's a guess |
|---|---|
| iMac 24-inch | Where air enters and leaves along the bottom edge |
| Mac mini, all of them | How high the parts sit |
| Mac Pro | Which fan is which: the order comes from [the 2019 Mac Pro](https://github.com/exabit-io/macpro-fand), which has the same case. Also how air gets past the panel at the back |
| MacBook Pro with a PROLED display | Exactly where the parts inside sit. [iFixit](https://www.ifixit.com/News/120152) opened the 14-inch and found it almost identical inside to the MacBook Pros before it, so Waft uses their layout |

Where the SSD sits comes from photos of one generation of each design. Waft assumes that it's in the same place in the others. The chip is simplified too, and on some Macs drawn larger than it is.

**So far, fan control has been tried on three Macs**: a 16-inch MacBook Pro with M1 Max, a 14-inch MacBook Pro with M5 and a Mac mini with M4. For the others it follows published research, and every model goes through a simulated day in Waft's tests, from a cool morning to overheating and sleep. A simulation isn't a Mac, though, so Waft tells you before you use it on a Mac nobody has confirmed. If you have one, [your report helps everyone](CONTRIBUTING.md#tell-us-how-your-mac-does).

## If something goes wrong

Choose **Help > Report a Problem** in Waft. It shows you exactly what it would share, then opens a filled-in form here. Nothing is sent until you press the button on GitHub.

To remove Waft, first click **Remove…** next to the fan helper in Waft's settings, then drag Waft to the Trash. If you built it yourself, `make uninstall` does both.

## How it's made

Waft is written in Swift, with SwiftUI, RealityKit and a small Metal renderer of its own. It has no dependencies, and there are no 3D files in it.

- **[Light](docs/performance.md).** An open window needs less than a quarter of the energy it did in version 0.9, and the menu bar item a tenth. The page shows what helped, what didn't, and how it was measured.
- **[Careful](#is-it-safe-to-control-the-fans).** Only a small helper has an administrator's rights. It listens to nobody but Waft, and gives the fans back if Waft stops answering.
- **[Exact](docs/architecture.md#the-3d-mac).** Every Mac is a file of measurements, taken from pictures of the real one. Waft builds the 3D model from that.
- **[Tested](docs/architecture.md#tests).** Each of the 66 Mac models lives through a simulated day, and after every change, a Mac at GitHub opens and closes the finished app.

## Contributing

Adding or correcting a Mac means editing one JSON file. [CONTRIBUTING.md](CONTRIBUTING.md) says how, and [How Waft works](docs/architecture.md) explains the rest.

Waft is available under the [MIT licence](LICENSE) and builds on [other people's work](THIRD_PARTY.md). It isn't affiliated with Apple.
