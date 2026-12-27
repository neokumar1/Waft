# Contributing to Waft

## Tell us how your Mac does

The most useful thing you can do is try Waft on a Mac nobody has tested. Open an issue with your model identifier (Apple menu > About This Mac > More Info > System Report) and say whether:

1. the name, chip, core counts and number of fans are right
2. the temperatures look sensible, and which ones are missing or misnamed
3. Smart, Manual and Max change the fan speed, and System gives it back
4. the left and right fans are the right way round
5. the vents and airflow match your Mac

## Build and test

```
make run      build Waft and open it
make test     run every test
make renders  draw every Mac to build/renders
```

You can also open the folder in Xcode. `CONFIG=debug make run` builds faster, and debug builds can open in a chosen state without touching your fans:

```
open -n build/Waft.app --env WAFT_SHOW=inside,smart,dark
```

The words are listed in `Sources/Waft/Model/DebugState.swift`.

## Where things are

| Folder | What's in it |
|---|---|
| `Sources/WaftCore` | Reading sensors and fans, sensor names, what this Mac is, the fan curve |
| `Sources/FanControl` | Every rule about taking and giving back the fans |
| `Sources/WaftHelper` | The root helper: a thin layer around `FanControl` |
| `Sources/WaftStage` | The 3D Mac |
| `Sources/Waft` | The app |

## Add or correct a Mac

Each Mac is a JSON file in `Sources/WaftStage/Resources/Macs`. Copy the closest one, change it, then run `make renders` and look at the pictures. `make test` checks the file.

- Lengths are millimetres. The origin is the middle of the Mac's footprint on the desk: x goes right, y goes up, z comes towards you.
- `source` links to Apple's specifications for the outside dimensions.
- `flows` are the paths air takes. Follow the real vents.
- Add a model identifier to `verified` once someone has compared it with the real Mac.

## Name a sensor

Sensor names are in `Sources/WaftCore/SMC/SensorCatalog.swift`. Add a name only if you can say how you know it, such as a reading that rises when one part is busy. Otherwise leave the sensor under "unidentified".

## Two rules

- **Anything that changes fans goes through `FanController` and comes with a test.** Every way out must end with macOS in control.
- **Every feature needs a reason.** Waft leaves things out on purpose. Open an issue before building something new.
