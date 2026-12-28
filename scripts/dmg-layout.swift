// Arranges the installer's window: Waft on the left, Applications on the right, an arrow between them.
//
//   scripts/swift.sh scripts/dmg-layout.swift <the open disk>
//
// Finder keeps a folder's layout in .DS_Store, a format Apple doesn't describe. Asking Finder to
// write one needs a person at a screen and puts their user name in it, so this writes the few
// records it takes.
import AppKit

let window = CGSize(width: 640, height: 400), iconSize = 128.0
let places = ["Waft.app": CGPoint(x: 168, y: 190), "Applications": CGPoint(x: 472, y: 190)]
let picture = ".background.tiff"

// MARK: - The picture

/// Finder writes the names in black or in white, depending on the Mac's appearance and the version
/// of macOS. At this brightness both can be read (about 4.5:1), so only the hue changes.
func background(_ across: Double) -> CGColor {
    let brightness = 0.18
    var color = NSColor.black
    func light(_ value: CGFloat) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    var low = 0.0, high = 1.0
    for _ in 0..<20 {
        let middle = (low + high) / 2
        color = NSColor(hue: 0.60 - 0.08 * across, saturation: 0.55, brightness: middle, alpha: 1).usingColorSpace(.sRGB)!
        let luminance = 0.2126 * light(color.redComponent) + 0.7152 * light(color.greenComponent) + 0.0722 * light(color.blueComponent)
        if luminance < brightness { low = middle } else { high = middle }
    }
    return color.cgColor
}

func draw(scale: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(window.width) * scale, pixelsHigh: Int(window.height) * scale, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .retagging(with: .sRGB)!
    rep.size = window
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let steps = stride(from: 0.0, through: 1, by: 0.05).map { $0 }
    let hues = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: steps.map(background) as CFArray, locations: steps.map { CGFloat($0) })!
    context.drawLinearGradient(hues, start: CGPoint(x: 0, y: window.height), end: CGPoint(x: window.width, y: 0), options: [])

    let middle = CGPoint(x: window.width / 2, y: window.height - 190)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(5)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
    context.move(to: CGPoint(x: middle.x - 40, y: middle.y))
    context.addLine(to: CGPoint(x: middle.x + 40, y: middle.y))
    context.move(to: CGPoint(x: middle.x + 18, y: middle.y + 22))
    context.addLine(to: CGPoint(x: middle.x + 40, y: middle.y))
    context.addLine(to: CGPoint(x: middle.x + 18, y: middle.y - 22))
    context.strokePath()
    return rep
}

// MARK: - Finder's records

extension Data {
    mutating func add(_ value: some FixedWidthInteger) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ text: String) { append(contentsOf: text.utf8) }
    /// A name in a field of a fixed size, after its length.
    mutating func add(name: String, size: Int) {
        let bytes = Array(name.utf8.prefix(size - 1))
        append(contentsOf: [UInt8(bytes.count)] + bytes + [UInt8](repeating: 0, count: size - 1 - bytes.count))
    }
    func padded(to size: Int) -> Data {
        precondition(count <= size, "\(count) bytes don't fit in \(size)")
        return self + Data(count: size - count)
    }
}

/// Where the picture is, in the form Finder has used since the first Macs: an alias.
func alias(to name: String, on disk: URL) throws -> Data {
    let values = try disk.resourceValues(forKeys: [.volumeNameKey, .volumeCreationDateKey]), volume = values.volumeName ?? "Waft"
    let file = try FileManager.default.attributesOfItem(atPath: disk.appending(path: name).path)
    /// Seconds since 1904, when the Mac's calendar starts.
    func time(_ date: Date?) -> Double { (date?.timeIntervalSince1970 ?? 0) + 2_082_844_800 }
    let made = time(values.volumeCreationDate), created = time(file[.creationDate] as? Date), root: UInt32 = 2
    let number = UInt32(truncatingIfNeeded: file[.systemFileNumber] as? UInt64 ?? 0)

    var rest = Data()
    rest.add(UInt16(2)) // version
    rest.add(UInt16(0)) // a file
    rest.add(name: volume, size: 28)
    rest.add(UInt32(made))
    rest.add("H+")
    rest.add(UInt16(5)) // a disk that can be ejected
    rest.add(root)
    rest.add(name: name, size: 64)
    rest.add(number)
    rest.add(UInt32(created))
    rest.append(Data(count: 8)) // no type or creator
    rest.add(Int16(-1)) // not relative to another file
    rest.add(Int16(-1))
    rest.append(Data(count: 16))
    func tag(_ kind: Int16, _ value: Data) {
        rest.add(kind)
        rest.add(UInt16(value.count))
        rest.append(value)
        if value.count % 2 == 1 { rest.append(0) }
    }
    func wide(_ text: String) -> Data {
        var data = Data()
        data.add(UInt16(text.utf16.count))
        text.utf16.forEach { data.add($0) }
        return data
    }
    tag(2, Data("\(volume):\(name)".utf8))
    tag(14, wide(name))
    tag(15, wide(volume))
    tag(18, Data("/\(name)".utf8))
    tag(19, Data("/Volumes/\(volume)".utf8))
    tag(-1, Data())

    var alias = Data(count: 4)
    alias.add(UInt16(rest.count + 6))
    return alias + rest
}

/// One thing Finder remembers about a file in the folder, or about the folder itself (".").
struct Record {
    var file: String, id: String, type: String, value: Data

    init(_ file: String, _ id: String, list: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        self.init(file, id, blob: data)
    }
    init(_ file: String, _ id: String, blob: Data) {
        (self.file, self.id, type, value) = (file, id, "blob", Data())
        value.add(UInt32(blob.count))
        value.append(blob)
    }
    init(_ file: String, _ id: String, number: UInt32) {
        (self.file, self.id, type, value) = (file, id, "long", Data())
        value.add(number)
    }
    init(_ file: String, _ id: String, code: String) { (self.file, self.id, type, value) = (file, id, "type", Data(code.utf8)) }

    var data: Data {
        var data = Data()
        data.add(UInt32(file.utf16.count))
        file.utf16.forEach { data.add($0) }
        data.add(id)
        data.add(type)
        return data + value
    }
}

/// The file is a small disk of its own, split into blocks whose sizes are powers of two. Three are
/// enough: a list of the blocks, a description of the tree, and the tree's only page.
func store(_ records: [Record]) -> Data {
    let records = records.sorted { ($0.file.lowercased(), $0.id) < ($1.file.lowercased(), $1.id) }
    let tree = (offset: 32, power: 5), list = (offset: 2048, power: 11), page = (offset: 4096, power: 12)

    var blocks = Data()
    blocks.add(UInt32(3))
    blocks.add(UInt32(0))
    for block in [list, tree, page] { blocks.add(UInt32(block.offset | block.power)) }
    blocks.append(Data(count: (256 - 3) * 4))
    blocks.add(UInt32(1))
    blocks.add(name: "DSDB", size: 5)
    blocks.add(UInt32(1)) // the tree is block 1
    // What's free: one piece of every size that isn't used above.
    for power in 0..<32 {
        let isFree = (6...10).contains(power) || (13...30).contains(power)
        blocks.add(UInt32(isFree ? 1 : 0))
        if isFree { blocks.add(UInt32(1) << power) }
    }

    var description = Data()
    for value in [2, 0, records.count, 1, 4096] { description.add(UInt32(value)) } // its page is block 2

    var leaf = Data()
    leaf.add(UInt32(0))
    leaf.add(UInt32(records.count))
    records.forEach { leaf.append($0.data) }

    var file = Data()
    file.add(UInt32(1))
    file.add("Bud1")
    for value in [list.offset, 1 << list.power, list.offset] { file.add(UInt32(value)) }
    file = file.padded(to: 4 + tree.offset)
    file.append(description.padded(to: list.offset - tree.offset))
    file.append(blocks.padded(to: page.offset - list.offset))
    file.append(leaf.padded(to: 1 << page.power))
    return file
}

// MARK: -

guard CommandLine.arguments.count == 2 else { fatalError("Usage: dmg-layout.swift <the open disk>") }
let disk = URL(filePath: CommandLine.arguments[1])
let image = NSImage(size: window)
[1, 2].forEach { image.addRepresentation(draw(scale: $0)) }
try image.tiffRepresentation(using: .lzw, factor: 0)!.write(to: disk.appending(path: picture))

let bars = ["ShowPathbar", "ShowSidebar", "ShowStatusBar", "ShowTabView", "ShowToolbar", "ContainerShowSidebar"]
var frame: [String: Any] = Dictionary(uniqueKeysWithValues: bars.map { ($0, false) })
// The title bar is part of the window's height.
frame["WindowBounds"] = "{{200, 200}, {\(Int(window.width)), \(Int(window.height) + 28)}}"
let view: [String: Any] = [
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": iconSize, "textSize": 13.0, "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false,
    "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "backgroundType": 2, "backgroundImageAlias": try alias(to: picture, on: disk),
    "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
]
var records = [try Record(".", "bwsp", list: frame), try Record(".", "icvp", list: view), Record(".", "icvl", code: "icnv"), Record(".", "vSrn", number: 1)]
for (name, place) in places {
    var blob = Data()
    blob.add(UInt32(place.x))
    blob.add(UInt32(place.y))
    blob.append(contentsOf: [255, 255, 255, 255, 255, 255, 0, 0])
    records.append(Record(name, "Iloc", blob: blob))
}
try store(records).write(to: disk.appending(path: ".DS_Store"))
