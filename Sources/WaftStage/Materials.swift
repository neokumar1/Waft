import AppKit
import RealityKit

@MainActor
enum Materials {
    static func color(_ rgb: SIMD3<Double>) -> NSColor { NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1) }

    static func aluminium(_ finish: Finish) -> PhysicallyBasedMaterial {
        surface([finish.red, finish.green, finish.blue], metallic: finish.isDark ? 0.75 : 0.9, roughness: 0.42)
    }

    static func surface(_ rgb: SIMD3<Double>, metallic: Float = 0, roughness: Float = 0.5) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color(rgb))
        material.metallic = .init(floatLiteral: metallic)
        material.roughness = .init(floatLiteral: roughness)
        // Dark plastics and circuit boards should stay dark under the studio lights.
        if metallic < 0.2 { material.specular = .init(floatLiteral: 0.32) }
        return material
    }

    static let keys = surface([0.035, 0.035, 0.04], roughness: 0.55)
    static let glass: PhysicallyBasedMaterial = {
        var material = surface([0.01, 0.01, 0.012], roughness: 0.08)
        material.clearcoat = .init(floatLiteral: 0.6)
        return material
    }()
    static let copper = surface([0.80, 0.47, 0.32], metallic: 1, roughness: 0.34)
    static let circuit = surface([0.055, 0.10, 0.095], roughness: 0.6)
    static let chipPackage = surface([0.06, 0.065, 0.07], roughness: 0.4)
    static let darkPlastic = surface([0.055, 0.055, 0.06], roughness: 0.6)
    static let hinge = surface([0.03, 0.03, 0.032], roughness: 0.7)
    static let opening = surface([0.01, 0.01, 0.01], roughness: 0.9)

    /// A material that starts out as itself and glows with its temperature.
    static func heated(_ base: SIMD3<Double>, metallic: Float, roughness: Float, temperature: Double?, selected: Bool) -> PhysicallyBasedMaterial {
        guard let temperature else { return surface(base, metallic: metallic, roughness: roughness) }
        let heat = Thermal.rgb(temperature)
        // Cool parts keep their own colour. Heat is what should catch the eye.
        let warmth = min(max((temperature - 28) / 52, 0), 1)
        let amount = 0.10 + 0.72 * warmth
        // Keep hot colours below the point where the lights would wash them out.
        let lit = heat * (1 - 0.42 * warmth)
        var material = surface(base + (lit - base) * amount, metallic: metallic * Float(1 - amount), roughness: max(roughness, 0.45))
        material.specular = .init(floatLiteral: 0.2)
        material.emissiveColor = .init(color: color(heat))
        material.emissiveIntensity = Float(0.02 + 0.22 * warmth * warmth) + (selected ? 0.3 : 0)
        return material
    }
}
