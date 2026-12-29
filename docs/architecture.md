# How Waft works

Waft is about 13,000 lines of code, nearly all Swift, with no dependencies. This page explains the decisions that aren't obvious from the code.

```mermaid
flowchart LR
    subgraph account["Your account"]
        app["Waft<br/>the app"]
        stage["WaftStage<br/>the 3D Mac"]
    end
    subgraph root["Root"]
        helper["WaftHelper"]
        rules["FanController<br/>every rule about the fans"]
    end
    smc[("SMC<br/>sensors and fans")]
    app --> stage
    app -- "reads" --> smc
    app -- "asks for speeds, over XPC" --> helper
    helper --> rules
    rules -- "sets" --> smc
```

| Module | What it does | May use |
|---|---|---|
| `WaftCore` | Reads sensors and fans, knows sensor names and which Mac this is, works out the Smart curve | macOS only |
| `FanControl` | Takes fans from macOS and gives them back | `WaftCore` |
| `WaftHelper` | The root helper. Connects `FanControl` to XPC, sleep and shutdown, and nothing else | `FanControl` |
| `WaftStage` | Builds and draws the 3D Mac. Knows nothing about fans or sensors beyond the numbers it's given | `WaftCore` |
| `Waft` | The app | everything but `FanControl` |

## Controlling the fans

Apple doesn't document any of this, so the rules assume that every step can fail.

**Taking them.** On M1, M2 and M5, a fan accepts manual mode directly. Many M3 and M4 Macs refuse until an unlock key is set and macOS lets go, which can take a few seconds. The hardware accepts a change at once but keeps reporting the old value for a while, up to 280 ms on an M1 Max, so nothing counts until it has been read back.

**Giving them back.** Every path that isn't a fresh, valid request ends in `release()`, which writes, reads back and repeats until the hardware agrees:

| What happens | Who notices | What follows |
|---|---|---|
| Waft quits or crashes | The connection closes | Given back at once |
| Waft hangs | 10 seconds without a word | Given back |
| The temperature can't be read | 10 seconds without a reading | Given back |
| A core sensor with a name reaches 95 °C | The helper, every second | Full speed until they're all below 85 °C |
| The Mac goes to sleep | The helper, before it does | Given back |
| Someone switches to another account | Waft | Given back until you return, because that account may have a Waft of its own |
| Another app changes the fans three times in a minute | The helper, every second | Given back, and Waft steps aside |
| The helper itself dies | It left a mark in `/var/run` | macOS restarts it, and it gives the fans back first |

**Which temperature counts.** Only sensors with a name do, the same ones Waft shows, or all core sensors on a chip that has no names yet. An M1 Max has 27 more on its cores. The hottest of those read 5 to 12 °C more over half a minute of light work, but Apple doesn't say whether they show real hot spots. The Mac's own protection doesn't depend on any of this.

**What it gained.** `FanChange` compares the minute before a change with the latest one, once the fans have had 15 seconds to get there and the Mac 90 to settle. It says so while it waits, and it calls the comparison unfair when power use differs by more than 10%, or when faster fans seem to have warmed the Mac, because then something else did. Less than 4 °C is "no clear difference": on a working M1 Max whose fans never moved, two such minutes differed by 2 °C or more in 43% of comparisons, and by 4 °C or more in 8%. It keeps quiet when power use is unknown, when the fans changed by less than 500 rpm, and when the minute before was unsteady. Changes in quick succession, such as those from dragging a slider, count as one.

The rules take the time as a number and the hardware as a protocol, so the tests run hours of trouble in a few milliseconds: writes that fail, readings that lag, a rival app, a helper that dies halfway.

## Trusting the right app

A root helper that sets fan speeds must not take orders from just anyone. Usually it checks for the developer's paid Apple signature, which Waft doesn't have. So Waft brings a certificate of its own. Nobody vouches for it, but that isn't the question here: it only has to be the same one as last time. Installing the helper writes "Waft, signed with this certificate" into a file only root can change, and macOS checks it for every connection. `CodeIdentity` writes these sentences, and a Waft without a certificate says "exactly this build" instead.

That's also how an update works without a password. Waft hands over the new helper as plain data, not as a place to read it from, so nobody can swap it on the way. `HelperUpdate` writes it where only root can, checks that copy, refuses anything older and moves it into place. Then the old helper gives the fans back and stops, and the next message starts the new one.

## The 3D Mac

Each Mac is a JSON file of measurements: the case, ports, vents, parts and the paths air takes. `MacBuilder` turns it into shapes, so correcting a vent means changing a number. There are no 3D files, and no artwork by Apple.

**Air looks and behaves the same on every Mac.** A body file only says where it goes. `Airflow` decides the rest:

- Every strand is one unbroken line. Cool air comes in through an opening, crosses the parts and winds into the fan the way its blades turn. Warm air unwinds, crosses the fins and leaves nearly straight.
- Colour is only ever temperature: blue for the room's air, violet once it's warm, red when it's hot.
- The number of strands and their pace are only ever the fan's speed.
- Thickness, spacing and reach are measured against the Mac, so they look alike on a Mac mini and a Mac Pro. None has more than 400 strands.

The insides of the MacBook Pros were measured on Apple's own films of them, on the X-ray in [iFixit's teardown](https://www.ifixit.com/News/54122/macbook-pro-2021-teardown) and on Apple's [exploded view](https://support.apple.com/en-us/100550). The others were measured on photos: the MacBook Airs, MacBook Neo and Mac Studio on iFixit's repair guides, the iMac and Mac Pro on Apple's repair manuals, and the ports on the pictures in Apple's user guides ([Mac Pro](https://support.apple.com/guide/mac-pro/apd6305dc263/mac), for example). Pictures from below show left and right swapped. The 14 and 16-inch models are laid out alike, but one is not the other stretched: the larger one has larger fans in a slightly different place. Their ports were measured on Apple's side views ([14-inch](https://support.apple.com/en-us/111901), [16-inch](https://support.apple.com/en-us/111902)).

- **While the camera rests, only the air and the fans are drawn.** RealityKit would draw the whole Mac again for every frame, just to move a few strands. `AirPass` keeps the finished picture of the Mac and a map of how far away each point is, and the graphics chip draws the strands over it by itself. RealityKit takes over again as soon as you turn the Mac, and tests hold the two to the same look, with the case closed and open.
- **Turning blades are a short film.** They look the same again after one gap between two of them, so RealityKit draws 16 positions on the way there once, and those are played over and over, each fading into the next. When a part glows warmer or cooler, one new picture is enough. A fan that fills a large window would need too much memory for that, so then RealityKit goes on drawing.
- **RealityKit draws into a plain Metal view** through `RealityRenderer`, so the app and `make renders` share the same code.
- **All the air is one mesh.** RealityKit does some bookkeeping for each mesh that changes, and that cost far more than working out the air.
- **One spring moves the camera**, from wherever it is and at the speed it has, so you can change your mind halfway. The sidebar uses the same spring and moves with it.
- **It reads less while nobody is looking.** With no window or menu to be seen, no alert set and macOS in charge of the fans, also because Smart leaves them to it, Waft reads the chip, the fans and the power every five seconds instead of two, and everything else every half a minute. A window that others cover doesn't count, and neither does any window while the display sleeps. Opening the menu reads all of it at once.
- **Readings don't wait for the fans.** Some Macs take half a minute to let go of them, and Smart asks for them when the chip gets hot. The menu bar and the heat alert go on in the meantime.
- **It draws only as often as someone looks**: 60 times a second while the case is open or the pointer is over the window, 30 while Waft is only somewhere to be seen, and not at all when nothing moves or other windows cover it.
- **Only the fan speeds roll on the 3D Mac.** SwiftUI draws rolling digits with the processor. Seven temperatures doing it with every reading cost a third more than the whole open Mac, so those just change. The speeds are averages of the last few readings, so they rest while the fans hold their pace. See `SteadySpeed`.
- **Large windows are drawn a little smaller and enlarged.** RealityKit takes memory for drawing in blocks of 132 MB, and a full screen would need four of them. `Enlarger` keeps it to two.
- **It gets by with less when it has to.** In Low Power Mode, and when the Mac is so hot that macOS slows it down, Waft draws half as many frames. On a Mac with 8 GB, and on any other while memory is short, it never draws more than 3.2 million pixels, which is one block and the window it opens with. macOS enlarges the rest. It also gives back its finished pictures while other windows cover it. Rolling digits keep no copies on a Mac with 8 GB. `LightMode` decides, so there's no setting for it.
- **Something is there at once.** Building the 3D Mac takes about a second. Until then, Waft shows how it looked last time. If there's no such picture yet, as the very first time or the first time in Dark Mode, macOS's own picture of the Mac stands in.
- **Your wallpaper** is shrunk and kept in memory for the Mac's screen. Waft also saves a picture of the 3D Mac to show while its window opens, and your wallpaper is visible on the screen in it. That picture stays in `~/Library/Caches/dev.waft.Waft`, which only you can read, and uninstalling deletes it.

Measured on a 16-inch MacBook Pro with M1 Max, with fans that waver as real ones do:

| | Memory | One CPU core |
|---|---|---|
| Only the menu bar item | 21 MB | 0.2% |
| Window open | 350 to 420 MB | 3 to 4%, and up to 10% with the pointer over it |
| Window covered by others | 360 to 410 MB | 0.2% |
| Menu open | 40 to 60 MB | 5 to 10%, for as long as numbers keep changing |
| Window as large as the screen | 640 to 680 MB | 4 to 5% |
| The same as on a Mac with 8 GB | 350 to 400 MB on a MacBook, 410 to 440 MB on an iMac | |
| Inside the open case, fans at full speed | 390 to 430 MB | 6 to 8%, and 10 to 12% with a card open |

While a fan changes its speed, its digits roll, and an open window needs about three times as much for that moment.

The Mac with 8 GB is a pretend one: this Mac, with the limits for small ones and a window as large as theirs. `scripts/rsi-check.sh` measures all of this again and says when a small Mac would need too much. [How Waft got light](performance.md) tells the story behind the numbers.

About 200 MB of that is RealityKit itself: a scene with nothing but a grey box needs as much. It keeps most of it until Waft quits, even after the window closes. So a minute later Waft opens a fresh copy of itself and hands over the last hour, the highest temperatures and the events for a report, in a file only you can read. The fresh copy reads that file, deletes it and asks the old one to quit. A message about a crash, a problem with the fans or a newly tried Mac goes along too, if nobody has answered it yet. This happens only while **Keep Waft in the menu bar** is on, no window, menu or question is open, and the fans are steady (`QuietRestart`, `AppModel.isQuiet`).

If Waft is running the fans, the order matters. The file also says how fast they turn. The fresh copy asks the helper for the same speeds first, and only then asks the old one to quit, which hangs up without giving the fans back. The helper returns them to macOS when its last connection ends, so if anything goes wrong in between, that's where they go. If the fresh copy doesn't start, the old one stays.

## The installer

`make release` puts Waft and a link to the Applications folder on a disk image. How its window looks is up to Finder, which keeps that in `.DS_Store`, a format Apple doesn't describe. `scripts/dmg-layout.swift` writes the six records it takes. That works on GitHub, where nobody is looking at a screen, and leaves out the user name Finder would add.

macOS can't run anything when an installer's window closes. So Waft offers to throw the image away once its first steps are done, and only if the image is open and holds that very build of Waft.

## Tests

`make test` runs 256 tests, written with Swift Testing. Besides the fan rules, they check that:

- each of the 66 models gets through a day with every kind of fan firmware anyone has documented, and the worst mixture of them: quiet, slowly warmer, too hot, asleep, back with macOS, and with Waft crashing. So do a Mac Waft has never heard of, one whose sensors say nothing, a virtual one, and one without graphics
- Waft knows every Mac with Apple silicon that macOS itself lists
- every Mac's air starts and ends at a vent, follows the same rules on all of them, and nothing sticks out of its case
- ports and SSDs that were measured in Apple's pictures and in teardowns stay where they were found
- every control has a name that VoiceOver can speak, by using the app through macOS's accessibility interface
- a problem report never holds a name, a path or a serial number
- the script that installs the helper refuses files it shouldn't trust

On GitHub, `scripts/check-app.swift` also starts the whole app, on macOS 26. It opens the window, waits for the fresh copy that gives the memory back, opens the window again, quits, and looks for crash reports.

What can't be tested without a Mac to hand is whether its fans obey. That's what [reports](../CONTRIBUTING.md#tell-us-how-your-mac-does) are for.
