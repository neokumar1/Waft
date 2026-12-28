import RealityKit
import SwiftUI
import WaftCore

extension MacBody.Part {
    /// Whether two parts lie in the same plane and touch, so one has to make room for the other.
    func meets(_ other: Self) -> Bool {
        guard tilt == other.tilt, roll == other.roll else { return false }
        guard tilt == nil, roll == nil else { return true }
        return abs(at[1] - other.at[1]) < 6
    }
}

/// What's inside the case.
extension MacBuilder {
    /// Parts are drawn lying on their backs. Turning one over, or onto its right side, would
    /// mirror it, so its outline is flipped first and positions stay as they are in the Mac.
    private func isMirrored(_ part: MacBody.Part) -> Bool {
        if let roll = part.roll { return roll < 0 }
        return part.tilt == nil && body.cover == .bottom
    }

    func add(_ part: MacBody.Part) {
        guard part.at.count == 3, part.size.count == 3 else { return }
        isAddingAbove = part.above ?? false
        defer { isAddingAbove = false }
        let first = parts.count
        let holder = Entity().placed(part.at[0], part.at[1], part.at[2])
        holder.orientation = body.orientation(of: part)
        (isAddingAbove ? above : insides).addChild(holder)
        let w = part.size[0], h = part.size[1], d = part.size[2]
        let flip: CGFloat = isMirrored(part) ? -1 : 1
        func place(_ x: Float, _ z: Float) -> CGPoint { CGPoint(x: CGFloat(x) * flip, y: CGFloat(z)) }

        func bounds(_ x: Float, _ z: Float, _ width: Float, _ depth: Float, _ height: Float? = nil) -> BoundingBox {
            // Work out the box in stage space, allowing for parts that stand upright.
            let half = SIMD3(width / 2, (height ?? h) / 2, depth / 2) * Meshes.mm
            let center = SIMD3(x, (height ?? h) / 2, z) * Meshes.mm
            var box = BoundingBox()
            for corner in 0..<8 {
                let sign = SIMD3<Float>(corner & 1 == 0 ? -1 : 1, corner & 2 == 0 ? -1 : 1, corner & 4 == 0 ? -1 : 1)
                box = box.union(holder.convert(position: center + half * sign, to: root))
            }
            return box
        }
        func node(_ entity: Entity, base: SIMD3<Double>, metallic: Float = 0, roughness: Float = 0.5, strength: Double = 1) {
            parts.append(PartNode(id: part.id, label: part.label ?? "", group: part.group, fan: part.fan, entity: entity,
                                  bounds: bounds(0, 0, w, d), base: base, metallic: metallic, roughness: roughness, strength: strength))
        }

        switch part.kind {
        case .board:
            var outline = Path()
            for (index, point) in (part.path ?? []).enumerated() where point.count == 2 {
                if index == 0 { outline.move(to: place(point[0], point[1])) } else { outline.addLine(to: place(point[0], point[1])) }
            }
            if part.path == nil {
                // Follow the case's round corners in a desktop Mac.
                let radius = body.kind == .box ? max(shell.cornerRadius - (shell.width - w) / 2, 3) : 3
                outline = Meshes.outline(width: w, depth: d, radius: radius)
            } else { outline.closeSubpath() }
            // Leave room for fans that sit in the board.
            for fan in body.parts where fan.kind.isFan && fan.meets(part) {
                let radius = CGFloat(fan.size[0] / 2 + 3)
                let place = position(of: fan, on: part)
                outline = outline.subtracting(Path(ellipseIn: CGRect(x: place.x - radius, y: place.y - radius, width: radius * 2, height: radius * 2)))
                // A notebook's fans blow straight out through the board's back edge.
                if let outlet = fan.outlet, outlet.count >= 2, fan.turn == nil {
                    outline = outline.subtracting(Path(CGRect(x: place.x - CGFloat(outlet[0] / 2 + 3), y: place.y + CGFloat(outlet[1]) - 40,
                                                              width: CGFloat(outlet[0] + 6), height: CGFloat(-outlet[1]) + 40)))
                }
            }
            let board = Meshes.raise(outline, height: h)
            fix(board, .circuit)
            holder.addChild(board)
            // The bare gold edge that shows all the way round.
            let rim = Meshes.raise(outline.strokedPath(StrokeStyle(lineWidth: 0.7)), height: h * 0.9, segments: 4)
            fix(rim, .gold)
            holder.addChild(rim)
            addComponents(on: outline, board: part, to: holder)

        case .chip:
            addChip(part, to: holder, bounds: bounds)

        case .pipe, .cable:
            let points = (part.path ?? []).filter { $0.count == 2 }.map { SIMD3($0[0], 0, $0[1]) }
            guard points.count > 1 else { return }
            var line = Path()
            for (index, point) in Airflow.resample(points, count: points.count * 8).enumerated() {
                if index == 0 { line.move(to: place(point.x, point.z)) } else { line.addLine(to: place(point.x, point.z)) }
            }
            let isPipe = part.kind == .pipe
            let stroke = line.strokedPath(StrokeStyle(lineWidth: CGFloat(d), lineCap: isPipe ? .round : .butt, lineJoin: .round))
            let strip = Meshes.raise(stroke, height: h, chamfer: isPipe ? h * 0.42 : 0, segments: 4)
            holder.addChild(strip)
            // It carries the chip's heat, so it warms up with it.
            if isPipe, part.group != nil, part.tone == .black { node(strip, base: Self.blackMetal, metallic: 0.65, roughness: 0.4, strength: Self.hint) }
            else { fix(strip, isPipe ? Look(part.tone ?? .copper) : .ribbon) }

        case .cans:
            var cans = Path()
            for cell in part.cells ?? [] where cell.count == 4 {
                let middle = place(cell[0], cell[1])
                cans.addRoundedRect(in: CGRect(x: middle.x - CGFloat(cell[2] / 2), y: middle.y - CGFloat(cell[3] / 2), width: CGFloat(cell[2]), height: CGFloat(cell[3])),
                                    cornerSize: CGSize(width: 0.8, height: 0.8))
            }
            let boxes = Meshes.raise(cans, height: h, chamfer: 0.25, segments: 2)
            fix(boxes, Look(part.tone ?? .silver))
            holder.addChild(boxes)

        case .drums:
            for (height, cells) in Dictionary(grouping: (part.cells ?? []).filter { $0.count == 4 }, by: { $0[3] }).sorted(by: { $0.key < $1.key }) {
                let circles = cells.reduce(into: Path()) {
                    let middle = place($1[0], $1[1]), radius = CGFloat($1[2] / 2)
                    $0.addEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
                }
                let widest = cells.map { $0[2] }.max() ?? 0
                let drums = Meshes.raise(circles, height: height, chamfer: min(0.6, height * 0.2), segments: widest > 40 ? 24 : 6)
                fix(drums, Look(part.tone ?? .black))
                holder.addChild(drums)
            }

        case .fins:
            // Fins run across the short side, the way the air goes.
            var strips = Path()
            for offset in stride(from: -max(w, d) / 2, to: max(w, d) / 2, by: 2.1) {
                strips.addRect(w >= d ? CGRect(x: CGFloat(offset), y: CGFloat(-d / 2), width: 0.7, height: CGFloat(d))
                    : CGRect(x: CGFloat(-w / 2), y: CGFloat(offset), width: CGFloat(w), height: 0.7))
            }
            let fins = Meshes.raise(strips, height: h)
            holder.addChild(fins)
            if part.group != nil, part.tone == .black { node(fins, base: Self.blackMetal, metallic: 0.65, roughness: 0.4, strength: Self.hint) }
            else { fix(fins, Look(part.tone ?? .copper)) }

        case .heatsink:
            addHeatsink(part, flip: Float(flip), to: holder) { node($0, base: $1, metallic: $2, roughness: $3, strength: $4) }

        case .fan, .blower, .axial:
            addFan(part, flip: Float(flip), to: holder, bounds: bounds(0, 0, w, w))

        case .battery:
            let cell = Meshes.slab(width: w, depth: d, height: h, radius: 3.5, chamfer: 1)
            holder.addChild(cell)
            node(cell, base: [0.045, 0.046, 0.05], roughness: 0.42)
            // The pouch's folded edge.
            let seam = Meshes.raise(Meshes.outline(width: w - 5, depth: d - 5, radius: 2).strokedPath(StrokeStyle(lineWidth: 0.5)), height: 0.12, segments: 3)
            fix(seam, .seam)
            holder.addChild(seam.placed(0, h, 0))

        case .storage:
            let count = max(1, Int(max(w, d) / 16))
            let group = Entity()
            for index in 0..<count {
                let offset = (Float(index) - Float(count - 1) / 2) * max(w, d) / Float(count)
                let chip = Meshes.slab(width: w > d ? w / Float(count) - 2 : w, depth: w > d ? d : d / Float(count) - 2, height: h, radius: 0.6, chamfer: 0.15)
                group.addChild(w > d ? chip.placed(offset, 0, 0) : chip.placed(0, 0, offset))
            }
            holder.addChild(group)
            node(group, base: [0.07, 0.075, 0.08], roughness: 0.4)

        case .speaker, .power:
            // A square speaker is a round one, in a housing that just fits it.
            let isSquare = part.kind == .speaker && abs(w - d) < 4
            let block = Meshes.slab(width: w, depth: d, height: h, radius: min(w, d) * (isSquare ? 0.42 : 0.12), chamfer: 0.8)
            holder.addChild(block)
            fix(block, part.tone.map(Look.init) ?? .plastic)
            guard part.kind == .speaker, min(w, d) > 12 else { break }
            if part.tone == .pale {
                // An iMac's speaker chamber: a thin metal box, pressed with long ribs.
                let ribs = stride(from: -w / 2 + 20, through: w / 2 - 20, by: 28).reduce(into: Path()) {
                    $0.addRoundedRect(in: CGRect(x: CGFloat($1 - 3), y: CGFloat(-d * 0.36), width: 6, height: CGFloat(d * 0.72)), cornerSize: CGSize(width: 3, height: 3))
                }
                let raised = Meshes.raise(ribs, height: 0.9, chamfer: 0.35, segments: 5)
                fix(raised, .pale)
                holder.addChild(raised.placed(0, h, 0))
                break
            }
            // The driver: a long oval with a rolled edge, or a circle in a square speaker.
            let across = isSquare ? w * 0.78 : w * 0.62, along = isSquare ? d * 0.78 : d * 0.8
            let radius = min(across, along) / 2
            let driver = Meshes.raise(Meshes.outline(width: across, depth: along, radius: radius)
                .subtracting(Meshes.outline(width: across - 3, depth: along - 3, radius: radius - 1.5)), height: 0.5, chamfer: 0.15, segments: 10)
            fix(driver, .driver)
            holder.addChild(driver.placed(0, h, 0))

        case .spreader:
            var outline = Meshes.outline(width: w, depth: d, radius: min(5, min(w, d) * 0.2))
            if let points = part.path?.filter({ $0.count == 2 }), points.count > 2 {
                outline = Path { path in
                    path.addLines(points.map { place($0[0], $0[1]) })
                    path.closeSubpath()
                }
            }
            // Open fans need a hole in whatever holds them.
            for fan in body.parts where fan.kind == .axial && fan.meets(part) {
                let radius = CGFloat(fan.size[0] / 2 - 1), middle = position(of: fan, on: part)
                outline = outline.subtracting(Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)))
            }
            let plate = Meshes.raise(outline, height: h, chamfer: min(0.6, h * 0.2))
            holder.addChild(plate)
            // A black one over the chip warms up with it.
            if part.group != nil, part.tone == .black { node(plate, base: Self.blackMetal, metallic: 0.65, roughness: 0.4, strength: Self.hint) } else { fix(plate, Look(part.tone ?? .silver)) }
        }
        for index in first..<parts.count {
            parts[index].isAbove = part.above ?? false
            parts[index].hangs = body.hangs(part)
        }
    }

    private static let blackMetal: SIMD3<Double> = [0.115, 0.118, 0.125]
    /// How strongly cooling parts take on the chip's heat colour.
    private static let hint = 0.16

    /// Where a part sits on a board, in the board's own flat coordinates.
    private func position(of part: MacBody.Part, on board: MacBody.Part) -> CGPoint {
        let offset = SIMD3(part.at[0] - board.at[0], part.at[1] - board.at[1], part.at[2] - board.at[2])
        if let roll = board.roll { return CGPoint(x: CGFloat(roll > 0 ? offset.y : -offset.y), y: CGFloat(offset.z)) }
        if let tilt = board.tilt { return CGPoint(x: CGFloat(offset.x), y: CGFloat(tilt > 0 ? -offset.y : offset.y)) }
        return CGPoint(x: CGFloat(isMirrored(board) ? -offset.x : offset.x), y: CGFloat(offset.z))
    }

    // MARK: - Cooling

    private func addHeatsink(_ part: MacBody.Part, flip: Float, to holder: Entity,
                             node: (Entity, SIMD3<Double>, Float, Float, Double) -> Void) {
        let w = part.size[0], h = part.size[1], d = part.size[2]
        let isBlack = part.tone == .black
        let group = Entity()
        if let arc = part.arc, arc.count == 4 {
            // Fins that fan out around the fan, between two curved plates.
            let from = arc[2] * .pi / 180, to = arc[3] * .pi / 180, count = Int((to - from) * arc[1] / 2.1)
            func sector(_ inner: Float, _ outer: Float) -> Path {
                var path = Path()
                let steps = 40
                let angles = (0...steps).map { from + (to - from) * Float($0) / Float(steps) }
                func point(_ angle: Float, _ radius: Float) -> CGPoint { CGPoint(x: CGFloat(sin(angle) * radius * flip), y: CGFloat(cos(angle) * radius)) }
                path.addLines(angles.map { point($0, outer) } + angles.reversed().map { point($0, inner) })
                path.closeSubpath()
                return path
            }
            let fins = (0...count).reduce(into: Path()) { path, index in
                let angle = from + (to - from) * Float(index) / Float(count)
                let out = SIMD2(sin(angle) * flip, cos(angle)), side = SIMD2(out.y, -out.x) * 0.42
                let corners = [out * arc[0] - side, out * arc[1] - side, out * arc[1] + side, out * arc[0] + side]
                path.addLines(corners.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
                path.closeSubpath()
            }
            group.addChild(Meshes.raise(fins, height: h, segments: 1))
            let step = (arc[1] - arc[0]) * 0.42
            group.addChild(Meshes.raise(sector(arc[0], arc[1]), height: 1, segments: 1))
            // The near plate covers only the inner part, so the fins show.
            group.addChild(Meshes.raise(sector(arc[0], arc[0] + step), height: 1.2, chamfer: 0.3, segments: 1).placed(0, h - 1, 0))
            let line = Meshes.raise(sector(arc[0] - 1, arc[0]), height: 1.4, chamfer: 0.3, segments: 1)
            fix(line, chip.contains("Pro") ? .copper : .shield)
            holder.addChild(line.placed(0, h - 1, 0))
        } else {
            let base = Meshes.slab(width: w, depth: d, height: isBlack ? 1.4 : h * 0.18, radius: isBlack ? 1 : 3)
            if isBlack { group.addChild(base) } else { fix(base, Look(part.tone ?? .copper)); holder.addChild(base) }
            let gap: Float = isBlack ? 2.1 : 3.2, lid: Float = isBlack ? 1.4 : 0, bottom = isBlack ? 1.4 : h * 0.18
            let strips = stride(from: -w / 2 + 1, to: w / 2 - 1, by: gap).reduce(into: Path()) {
                $0.addRect(CGRect(x: CGFloat($1), y: CGFloat(-d / 2), width: CGFloat(gap * 0.3), height: CGFloat(d)))
            }
            group.addChild(Meshes.raise(strips, height: h - bottom - lid).placed(0, bottom, 0))
            if isBlack { group.addChild(Meshes.slab(width: w, depth: d, height: lid, radius: 1, chamfer: 0.4).placed(0, h - lid, 0)) }
        }
        // One mesh, because the whole block warms up together.
        let block = ModelEntity(mesh: Meshes.blank, materials: [])
        whenRaised.append { if let joined = Meshes.join([group], in: group)?.model { block.model?.mesh = joined.mesh } }
        holder.addChild(block)
        node(block, isBlack ? Self.blackMetal : [0.72, 0.73, 0.74], isBlack ? 0.6 : 0.9, isBlack ? 0.42 : 0.4, Self.hint)
    }

    static let blades = 13

    private func addFan(_ part: MacBody.Part, flip: Float, to holder: Entity, bounds: BoundingBox) {
        let index = part.fan ?? 0
        // The body file describes the fullest layout; the Mac knows how many it really has.
        guard index < fanCount else { return }
        let diameter = part.size[0], h = part.size[1], radius = diameter / 2
        func circle(_ r: Float) -> Path { Path(ellipseIn: CGRect(x: CGFloat(-r), y: CGFloat(-r), width: CGFloat(r * 2), height: CGFloat(r * 2))) }
        func fixed(_ path: Path, height: Float, at y: Float, chamfer: Float = 0, _ look: Look) {
            let piece = Meshes.raise(path, height: height, chamfer: chamfer, segments: 20)
            fix(piece, look)
            holder.addChild(piece.placed(0, y, 0))
        }
        let isAxial = part.kind == .axial, direction: Float = part.clockwise == false ? -1 : 1
        let inlet = part.inlet ?? radius * (part.kind == .blower ? 0.52 : isAxial ? 0.94 : 0.76)
        // In many notebooks the blades sit off-centre, where the housing leaves less room.
        let aside = (part.offset ?? 0) * flip, inletShape = circle(inlet).offsetBy(dx: CGFloat(aside), dy: 0)
        let rotor = Entity().placed(aside, 0.7, 0)
        let hubRadius = isAxial ? radius * 0.42 : part.inlet.map { $0 * 0.55 } ?? radius * (part.kind == .blower ? 0.26 : 0.36)

        if isAxial {
            // You can see straight through these: a ring around the blades, and struts behind.
            fixed(circle(radius).subtracting(circle(inlet)), height: h, at: 0, chamfer: 1, .housing)
            let struts = [0, 1].reduce(into: Path()) {
                $0.addPath(Path(CGRect(x: -CGFloat(inlet), y: -2, width: CGFloat(inlet * 2), height: 4)).applying(.init(rotationAngle: CGFloat($1) * .pi / 2 + .pi / 4)))
            }
            fixed(struts.union(circle(hubRadius)), height: 3, at: 0, .housing)
        } else {
            // The housing is a drum with a mouth on the side that faces the heatsink.
            var shape = circle(radius)
            if let outlet = part.outlet, outlet.count >= 2 {
                let reach = CGFloat(outlet[1]), width = CGFloat(outlet[0])
                shape = shape.union(Path(CGRect(x: -width / 2 + CGFloat(outlet.count > 2 ? outlet[2] : 0) * CGFloat(flip), y: min(reach, 0), width: width, height: abs(reach))))
                    .applying(.init(rotationAngle: CGFloat((part.turn ?? 0) * flip) * .pi / 180))
            }
            // Deep ones are two shells that meet halfway up, with a step around the lid.
            let step: Float = h > 20 ? 5 : 0
            fixed(shape, height: 0.5, at: 0, .housing)
            fixed(shape.subtracting(circle(radius - 1.4)), height: h - 1 - step, at: 0, chamfer: step > 0 ? 0.6 : 0, .housing)
            let lid = step > 0 ? shape.subtracting(shape.strokedPath(StrokeStyle(lineWidth: 4, lineJoin: .round))) : shape
            fixed(lid.subtracting(inletShape), height: 0.7 + step, at: h - 0.7 - step, chamfer: step > 0 ? 0.9 : 0.25, .housing)
            if step > 0 { fixed(shape.strokedPath(StrokeStyle(lineWidth: 0.35)), height: 0.5, at: h / 2, .seam) }
            // The rolled lip around the inlet catches the light.
            fixed(circle(inlet + 0.9).offsetBy(dx: CGFloat(aside), dy: 0).subtracting(inletShape), height: 0.35, at: h, chamfer: 0.12, .lip)
        }

        let hub = ModelEntity(mesh: .generateCylinder(height: (h - 1.4) * Meshes.mm, radius: hubRadius * Meshes.mm),
                              materials: [Materials.surface([0.10, 0.10, 0.11], metallic: 0.4, roughness: 0.3)])
        rotor.addChild(hub.placed(0, (h - 1.4) / 2, 0))
        let blades = isAxial ? 7 : Self.blades
        let mesh = isAxial ? Meshes.propeller(radius: inlet - 1.5, hub: hubRadius, height: h - 5, blades: blades)
            : Meshes.impeller(radius: radius - 2.6 - abs(aside), hub: hubRadius, height: h - 2.4, blades: blades, direction: direction)
        if let mesh {
            let shade: SIMD3<Double> = isAxial ? [0.10, 0.103, 0.11] : [0.30, 0.31, 0.33]
            rotor.addChild(ModelEntity(mesh: mesh, materials: [Materials.surface(shade, metallic: 0.5, roughness: 0.38)]).placed(0, isAxial ? 3 : 0, 0))
        }
        holder.addChild(rotor)
        let blurRadius = (inlet - 0.4) * Meshes.mm
        let blur = ModelEntity(mesh: .generateCylinder(height: 0.2 * Meshes.mm, radius: blurRadius), materials: [])
        holder.addChild(blur.placed(aside, h - 0.9, 0))
        fans.append(FanNode(index: index, direction: direction, rotor: rotor, blades: blades, blur: blur, blurRadius: blurRadius))
        parts.append(PartNode(id: part.id, label: part.label ?? "Fan", group: nil, fan: index, entity: Entity(), bounds: bounds, base: .zero))
    }

    // MARK: - Boards and chips

    /// Neat groups of small parts, laid out the way a real board is: power chips in rows with
    /// their coils, controllers ringed by tiny capacitors, and a few under metal shields.
    private func addComponents(on outline: Path, board: MacBody.Part, to holder: Entity) {
        let box = outline.boundingRect
        var random = SplitMix(state: 11)
        var black = Path(), coils = Path(), shields = Path(), specks = Path(), gold = Path()
        let neighbours = body.parts.filter { $0.id != board.id && $0.meets(board) }
        var taken = neighbours.filter { part in
            // A plate that draws heat from the chip lies flat on the board, so nothing can be under it.
            part.kind == .spreader ? part.group != nil : ![.board, .pipe, .cable, .cans, .drums, .speaker].contains(part.kind) && part.arc == nil
        }.map { part in
            let place = position(of: part, on: board)
            return CGRect(x: place.x - CGFloat(part.size[0] / 2 + 1.5), y: place.y - CGFloat(part.size[2] / 2 + 1.5),
                          width: CGFloat(part.size[0] + 3), height: CGFloat(part.size[2] + 3))
        }
        taken += neighbours.filter { $0.kind == .cans }.flatMap { part in
            let place = position(of: part, on: board), flip: Float = isMirrored(part) ? -1 : 1
            return (part.cells ?? []).filter { $0.count == 4 }.map {
                CGRect(x: place.x + CGFloat($0[0] * flip - $0[2] / 2 - 1), y: place.y + CGFloat($0[1] - $0[3] / 2 - 1), width: CGFloat($0[2] + 2), height: CGFloat($0[3] + 2))
            }
        }
        // Some heat pipes run so close to the board that there's no room under them either.
        for pipe in neighbours where pipe.kind == .pipe && pipe.tilt == nil && abs(pipe.at[1] - board.at[1]) - board.size[1] < 1.6 {
            let place = position(of: pipe, on: board), flip: Float = isMirrored(pipe) ? -1 : 1, room = CGFloat(pipe.size[2] / 2 + 1)
            let points = (pipe.path ?? []).filter { $0.count == 2 }.map { CGPoint(x: place.x + CGFloat($0[0] * flip), y: place.y + CGFloat($0[1])) }
            for (a, b) in zip(points, points.dropFirst()) {
                taken.append(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -room, dy: -room))
            }
        }
        func number(_ low: Float, _ high: Float) -> CGFloat { CGFloat(random.next(in: low...high)) }
        for _ in 0..<2600 {
            // Everything sits on a grid, square to the board.
            let x = (box.minX + number(0, 1) * box.width).rounded(), y = (box.minY + number(0, 1) * box.height).rounded()
            let kind = random.next(in: 0...1)
            let size: CGSize = kind < 0.10 ? CGSize(width: number(9, 15).rounded(), height: number(8, 12).rounded())
                : kind < 0.36 ? CGSize(width: number(5, 11).rounded(), height: number(5, 8).rounded())
                : kind < 0.70 ? CGSize(width: number(3, 6).rounded() * 3.4, height: 5)
                : CGSize(width: number(4, 9).rounded(), height: number(2, 5).rounded())
            let spot = CGRect(origin: CGPoint(x: x, y: y), size: size)
            let room = spot.insetBy(dx: -1.2, dy: -1.2)
            let corners = [CGPoint(x: room.minX, y: room.minY), CGPoint(x: room.maxX, y: room.minY), CGPoint(x: room.minX, y: room.maxY),
                           CGPoint(x: room.maxX, y: room.maxY), CGPoint(x: room.midX, y: room.midY)]
            guard corners.allSatisfy({ outline.contains($0, eoFill: false) }), !taken.contains(where: { $0.intersects(room) }) else { continue }
            taken.append(spot.insetBy(dx: -0.6, dy: -0.6))
            if kind < 0.10 {
                shields.addRoundedRect(in: spot, cornerSize: CGSize(width: 0.6, height: 0.6))
            } else if kind < 0.36 {
                black.addRect(spot.insetBy(dx: 1.1, dy: 1.1))
                var along = spot.minX + 0.6
                while along < spot.maxX - 0.8 {
                    specks.addRect(CGRect(x: along, y: spot.minY, width: 0.55, height: 0.8))
                    specks.addRect(CGRect(x: along, y: spot.maxY - 0.8, width: 0.55, height: 0.8))
                    along += 1.15
                }
            } else if kind < 0.70 {
                var along = spot.minX
                while along < spot.maxX - 2.5 {
                    coils.addRoundedRect(in: CGRect(x: along, y: spot.minY, width: 2.8, height: 2.8), cornerSize: CGSize(width: 0.4, height: 0.4))
                    specks.addRect(CGRect(x: along + 0.3, y: spot.minY + 3.5, width: 0.8, height: 1.3))
                    specks.addRect(CGRect(x: along + 1.7, y: spot.minY + 3.5, width: 0.8, height: 1.3))
                    along += 3.4
                }
            } else {
                var row = spot.minY
                while row < spot.maxY - 0.5 {
                    var along = spot.minX
                    while along < spot.maxX - 0.8 {
                        if random.next(in: 0...1) > 0.18 { specks.addRect(CGRect(x: along, y: row, width: 0.9, height: 0.5)) }
                        along += 1.5
                    }
                    row += 1.1
                }
            }
        }
        // Screw holes, ringed with gold.
        for _ in 0..<60 {
            let place = CGPoint(x: box.minX + number(0, 1) * box.width, y: box.minY + number(0, 1) * box.height)
            let spot = CGRect(x: place.x - 2.2, y: place.y - 2.2, width: 4.4, height: 4.4)
            guard outline.contains(CGPoint(x: spot.minX, y: spot.minY), eoFill: false), outline.contains(CGPoint(x: spot.maxX, y: spot.maxY), eoFill: false),
                  !taken.contains(where: { $0.intersects(spot) }) else { continue }
            taken.append(spot.insetBy(dx: -22, dy: -14))
            gold.addPath(Path(ellipseIn: spot).subtracting(Path(ellipseIn: spot.insetBy(dx: 1.1, dy: 1.1))))
        }
        for (path, height, look) in [(black, Float(0.9), Look.package), (coils, 1.3, .coil), (shields, 1.4, .shield),
                                         (specks, 0.45, .speck), (gold, 0.12, .gold)] where !path.isEmpty {
            let entity = Meshes.raise(path, height: height, segments: 2)
            fix(entity, look)
            holder.addChild(entity.placed(0, board.size[1], 0))
        }
    }

    /// The chip package: one die split into CPU and GPU areas, with memory beside it.
    private func addChip(_ part: MacBody.Part, to holder: Entity, bounds: (Float, Float, Float, Float, Float?) -> BoundingBox) {
        let w = part.size[0], h = part.size[1], d = part.size[2]
        let modules = chip.contains("Ultra") ? 8 : chip.contains("Max") ? 4 : 2
        // In notebooks the package is turned, with the memory in front of and behind the die.
        let isTurned = d > w
        let substrate = Meshes.slab(width: w, depth: d, height: h * 0.45, radius: 1.5, chamfer: 0.15)
        fix(substrate, .substrate)
        holder.addChild(substrate)
        // The gold line and the metal frame that stiffen the package.
        let outside = Meshes.outline(width: w - 1, depth: d - 1, radius: 1.2), inside = Meshes.outline(width: w - 3.4, depth: d - 3.4, radius: 0.8)
        let frame = Meshes.raise(outside.subtracting(inside), height: h * 0.2, chamfer: 0.08, segments: 4)
        fix(frame, .shield)
        holder.addChild(frame.placed(0, h * 0.45, 0))
        let trace = Meshes.outline(width: w + 2.2, depth: d + 2.2, radius: 2)
        let line = Meshes.raise(trace.subtracting(Meshes.outline(width: w + 0.8, depth: d + 0.8, radius: 1.6)), height: 0.15, segments: 4)
        fix(line, .gold)
        holder.addChild(line)
        let dieWidth = isTurned ? w * 0.74 : w * 0.52, dieDepth = isTurned ? d * 0.44 : d * 0.84
        // Apple's larger chips are mostly GPU.
        let cpuShare: Float = chip.contains("Max") || chip.contains("Ultra") ? 0.34 : chip.contains("Pro") ? 0.42 : 0.5
        let areas: [(id: String, label: String, group: SensorGroup, z: Float, depth: Float)] = [
            ("cpu", "CPU", .cpu, -dieDepth / 2 + dieDepth * cpuShare / 2, dieDepth * cpuShare),
            ("gpu", "GPU", .gpu, dieDepth / 2 - dieDepth * (1 - cpuShare) / 2, dieDepth * (1 - cpuShare)),
        ]
        for area in areas {
            let die = Meshes.slab(width: dieWidth, depth: area.depth - 0.5, height: h * 0.55, radius: 0.5, chamfer: 0.1)
            holder.addChild(die.placed(0, h * 0.45, area.z))
            parts.append(PartNode(id: area.id, label: area.label, group: area.group, entity: die,
                                  bounds: bounds(0, area.z, dieWidth, area.depth, nil),
                                  base: [0.52, 0.53, 0.56], metallic: 0.85, roughness: 0.2))
        }
        let memory = Entity()
        let perSide = modules / 2
        for index in 0..<modules {
            let side: Float = index < perSide ? -1 : 1
            let slot = Float(index % perSide)
            if isTurned {
                let width = (w - 5) / Float(perSide), depth = (d - 5 - dieDepth) / 2 - 1
                let module = Meshes.slab(width: width - 1, depth: depth, height: h * 0.45, radius: 0.5, chamfer: 0.1)
                memory.addChild(module.placed(-(w - 5) / 2 + width * (slot + 0.5), h * 0.45, side * (dieDepth / 2 + 1 + depth / 2)))
                continue
            }
            let depth = dieDepth / Float(perSide)
            let module = Meshes.slab(width: w * 0.17, depth: depth - 1.4, height: h * 0.4, radius: 0.5, chamfer: 0.1)
            memory.addChild(module.placed(side * w * 0.375, h * 0.45, -dieDepth / 2 + depth * (slot + 0.5)))
        }
        holder.addChild(memory)
        parts.append(PartNode(id: "memory", label: "Memory", group: .memory, entity: memory,
                              bounds: isTurned ? bounds(0, dieDepth / 2 + (d - dieDepth) / 4, w * 0.8, (d - dieDepth) / 2, nil)
                                  : bounds(w * 0.375, 0, w * 0.17, dieDepth, nil),
                              base: [0.04, 0.04, 0.044], roughness: 0.32))
    }
}
