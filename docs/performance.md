# How Waft got light

An app that watches your fans shouldn't be the reason they speed up. But Waft shows a 3D Mac with moving air, and version 0.9 drew all of it again for every frame. This page says what changed that, what didn't, and how it was measured.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="pictures/energy-dark.svg">
  <img src="pictures/energy-light.svg" alt="Energy the processor needs for Waft, version 0.9 and version 1.0. Window open: 56 and 12 milliwatts. Window as large as the screen: 68 and 15. Looking inside, now at twice as many frames: 76 and 24. A MacBook Air, which has no fans: 14 and 5. Only in the menu bar: 4.5 and 0.4.">
</picture>

While the fans turn, an open window needs less than a quarter of the energy it did. On a Mac without fans it's a third, and in the menu bar a tenth. A minute after you close the window, Waft uses 21 MB of memory.

## What helped

**Draw the Mac once.** While you only watch, nothing moves but the air and the fans. RealityKit would still draw every key and every port again, 30 or 60 times a second. Waft keeps the finished picture of the Mac and a map of how far away each point is, and draws the strands of air over it with a small Metal renderer of its own. As soon as you turn the Mac, RealityKit takes over again. Tests compare the two ways of drawing, so you can't see the change.

**A fan is a short film.** Turn a fan by the gap between two blades, and it looks the same again. RealityKit draws 16 positions on that short way, once. After that they're played over and over, each fading into the next. Looking inside the Mac now shows 60 frames a second instead of 30, for a third of the energy.

**Rest when nobody is looking.** When other windows cover Waft, it stops drawing. While macOS runs the fans, no alert is set and nothing of Waft can be seen but its menu bar item, it reads the sensors every five seconds instead of two. The item is only drawn again when it says something new.

**Give memory back by starting over.** RealityKit keeps about 300 MB for as long as the app runs, even without a window, and nothing we tried changed that. So a minute after you close the window, Waft opens a fresh copy of itself, hands over the last hour of readings, and quits. That leaves 21 MB. If Waft is running the fans, the new copy takes hold of them before the old one lets go.

## Macs with 8 GB

On a Mac with 8 GB, Waft never draws more than 3.2 million pixels, however large its window is. That's exactly the window it opens with, and one block of the memory RealityKit asks for. macOS enlarges the rest. Waft also gives back its finished pictures while other windows cover it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="pictures/small-macs-dark.svg">
  <img src="pictures/small-macs-light.svg" alt="Memory with a full-size window on Macs with 8 GB, before the limit and in version 1.0. MacBook Neo: 393 and 349 megabytes. MacBook Air 13-inch with M1: 399 and 356. MacBook Air 15-inch: 423 and 360. MacBook Pro 13-inch with M2: 419 and 383. MacBook Pro 14-inch with M3: 457 and 398. iMac 24-inch with M3: 610 and 441.">
</picture>

## The leak that wasn't one

Shortly before 1.0, a copy of Waft that had been open for a while needed 100 MB more than a fresh one. The tools for finding leaks found nothing.

The cause was the fan speeds. Their digits roll like a counter, and macOS keeps a picture of every digit in every size it has on its way. That came to 25,000 pictures and up to 150 MB. No test had shown it, because the pretend fans in the tests ran at a steady speed. Real fans are never quite steady. The two in the Mac this was measured on change by 12 and 22 rpm on average from one reading to the next. So every few seconds, a new speed appeared and its digits rolled. That also took more than half of the energy an open window needed.

Waft had a rule to keep the speeds calm, but it was made for readings that waver by less than 15 rpm. Real ones waver by up to 70. So Waft now shows the average of the last few readings, and starts over when a fan really changes its speed. In seven minutes, the speed of one fan changed 6 times on screen instead of 120, and it was never more than 15 rpm off instead of 69. After seven minutes, Waft needed 389 MB instead of 507.

On Macs with 8 GB, Waft also has SwiftUI roll the digits without keeping pictures. They look a little thinner for a third of a second, so it does that nowhere else. All of Waft's checks now have pretend fans that waver like real ones.

## What didn't help

- **Letting RealityKit give back its buffers while the Mac rests.** It gained nothing in a normal window, and the first frame of a turn took 40 milliseconds.
- **A cheaper menu.** Moving its bars instead of resizing them, shorter movements, fewer rolling numbers: it cost the same every time.
- **Asking macOS to clear freed memory** (`malloc_zone_pressure_relief`). It freed nothing.
- **Asking the fans for their limits less often.** The difference was too small to measure.
- **Shorter and coarser movements for the digits.** They cost as much as before. Only digits that rest are cheaper.
- **Measuring with pretend fans that hold their speed.** An open window seemed to need a quarter of the energy long before it did. With real fans it was still half.
- **Measuring old and new one after the other.** Once this said that the menu needed half as much as before. Side by side, it needed the same. Since then, both versions always run at the same moment.

## How it was measured

Everything on this page comes from one Mac, a 16-inch MacBook Pro with M1 Max and macOS 27.2. macOS itself counts the instructions, energy and memory of each app. For the energy chart, two copies of each version ran side by side for 20 seconds in each state, or 40 to 60 in the menu bar, and then again in the other order. This Mac's own fans turned at about 1,500 and 1,650 rpm meanwhile. For the MacBook Air, the M1 Max showed that Mac's model, in windows of two sizes.

What the numbers don't say:

- **They're not from a Mac with 8 GB.** The M1 Max kept to the same limits and opened windows with as many pixels, but it's a faster chip with more memory. If you have a small Mac, [tell us how Waft does there](../CONTRIBUTING.md#tell-us-how-your-mac-does).
- **The energy is the processor's alone**, without graphics and display.
- **An open window needs more memory than in version 0.9**, by up to 70 MB. That's the finished picture and the film of the fans, and it's what the energy was traded for.
- **About 200 MB is RealityKit itself.** A scene with nothing but a grey box needs as much. Only a 3D engine of its own would get Waft below that.

To repeat it, run `scripts/rsi-check.sh`. It measures Waft in eight states and fails if a small Mac would need too much. [How Waft works](architecture.md#the-3d-mac) has the technical side.
