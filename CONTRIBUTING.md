# Contributing to Waft

## Tell us how your Mac does

The most useful thing you can do is try Waft on a Mac nobody has confirmed. Once you've used fan control for a moment, Waft asks how it went and fills in [this form](https://github.com/neokumar1/Waft/issues/new?template=mac.yml) for you. Say whether:

1. the name, chip, cores and memory are right
2. the temperatures look sensible, and which ones are missing or misnamed
3. Smart, Manual and Max change the fan speed, and System gives it back
4. the left and right fans are the right way round, if there are two
5. the vents, the airflow and the parts inside match the real Mac

If something goes wrong instead, choose **Help > Report a Problem**.

## Build and test

```
make run      build Waft and open it
make test     run every test
make renders  draw every Mac to build/renders
```

You need Apple's command line tools (`xcode-select --install`), or Xcode if you prefer to open the folder there.

`CONFIG=debug make run` builds faster. A debug build has its own settings, apart from the Waft you use, but there's only one fan helper on a Mac: installing it from one build takes it away from the other.

### Look at any state, or any Mac

Debug builds can open in a chosen state without touching your fans:

```
open -n build/Waft.app --env WAFT_SHOW=inside,smart,dark
open -n build/Waft.app --env WAFT_MAC=Mac14,13
```

The second shows Waft as it looks on a Mac Studio, with your temperatures and pretend fans. All the words are in [`DebugState.swift`](Sources/Waft/Model/DebugState.swift). Add `private` before you share a picture, to hide your Mac's name and wallpaper.

### See what the helper is doing

Waft and its helper note key moments in macOS's log:

```
/usr/bin/log show --last 1h --predicate 'subsystem BEGINSWITH "dev.waft"'
```

## Where things are

| Folder | What's in it |
|---|---|
| `Sources/WaftCore` | Reading sensors and fans, sensor names, what this Mac is, the fan curve |
| `Sources/FanControl` | Every rule about taking and giving back the fans |
| `Sources/WaftHelper` | The root helper: a thin layer around `FanControl` |
| `Sources/WaftStage` | The 3D Mac |
| `Sources/Waft` | The app |

[How Waft works](docs/architecture.md) explains the decisions behind them.

## Add or correct a Mac

Each Mac is a JSON file in `Sources/WaftStage/Resources/Macs`. Copy the closest one, change it, and draw it:

```
scripts/swift.sh run WaftRender build/renders "Mac Studio"
```

Run it without a folder to see how to choose an angle or a colour. `make test` checks that air starts and ends at a vent and that nothing sticks out of the case.

- Lengths are millimetres. The origin is the middle of the Mac's footprint on the desk: x goes right, y goes up, z comes towards you.
- `source` links to Apple's specifications for the outside dimensions.
- `flows` say where air goes, and nothing about how it looks. Each `path` is a row of gates in the order the air passes them: lines (`from`, `to`) or parts of a circle that lies flat (`middle`, `radius`, `arc` in degrees, with 0 at the front and 90 on the right). An intake starts at its opening and an exhaust ends there. Leave out the fan itself, because air finds its own way around it. Follow the real vents.
- A fan's `clockwise` is how its blades turn, seen from where air goes in. In notebooks with two fans they are mirror images.
- Models that share a case can differ a little. `"fans": 1` keeps a port, part or flow for Macs with that many fans, and `"except": ["Mac15,3"]` leaves it off a model. `everyModelHasItsOwnPortsAndFans` in the tests lists what each one should have.
- `approximate` lists what you had to guess. Take something off the list when you've measured it, and change the table in the README too.
- Add a model identifier to `verified` once someone has confirmed the fans on that model. Waft then stops showing its notice there.

Look at teardowns and Apple's pictures as much as you like, but don't add them to the project.

## Name a sensor

Sensor names are in [`SensorCatalog.swift`](Sources/WaftCore/SMC/SensorCatalog.swift). Waft says “Performance Core 1” only on chips with exactly one sensor for each core, and “Performance Core Sensor 1” on the others. Add a name only if you can say how you know it, such as a reading that rises when one part is busy. Otherwise leave it out, and Waft lists the sensor as unidentified.

## Two rules

- **Anything that changes fans goes through `FanController` and comes with a test.** Every way out must end with macOS in control.
- **Every feature needs a reason.** Waft leaves things out on purpose. [Tell us your idea](https://github.com/neokumar1/Waft/issues/new?template=idea.yml) before you build something new.

Please follow our [code of conduct](CODE_OF_CONDUCT.md). Found a way to misuse the fan helper? [Report it privately](SECURITY.md).

If you publish a version of your own, change the address in [`Project.swift`](Sources/Waft/Model/Project.swift), so that problem reports and update checks go to you.
