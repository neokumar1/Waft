import AppKit
import RealityKit

@MainActor
enum Materials {
    static func color(_ rgb: SIMD3<Double>) -> NSColor { NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1) }

    static func aluminium(_ finish: Finish, shade: Double = 1) -> PhysicallyBasedMaterial {
        surface(SIMD3(finish.red, finish.green, finish.blue) * shade, metallic: finish.isDark ? 0.75 : 0.9, roughness: 0.36)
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

    static let keys: PhysicallyBasedMaterial = {
        var material = surface([0.062, 0.062, 0.068], roughness: 0.62)
        // Matte plastic, which stays dark even with a window behind it.
        material.specular = .init(floatLiteral: 0.14)
        return material
    }()
    static let glass: PhysicallyBasedMaterial = {
        var material = surface([0.008, 0.008, 0.01], roughness: 0.1)
        // Apple's glass is coated against reflections.
        material.specular = .init(floatLiteral: 0.16)
        return material
    }()
    /// The dark satin strip below a notebook's screen.
    static let strip = surface([0.20, 0.205, 0.215], metallic: 0.7, roughness: 0.40)
    static let copper = surface([0.80, 0.47, 0.32], metallic: 1, roughness: 0.34)
    static let circuit = surface([0.026, 0.030, 0.034], roughness: 0.5)
    static let gold = surface([0.72, 0.56, 0.28], metallic: 0.9, roughness: 0.35)
    static let chipPackage = surface([0.085, 0.088, 0.094], roughness: 0.3)
    static let coil = surface([0.27, 0.275, 0.28], metallic: 0.3, roughness: 0.5)
    static let shield = surface([0.50, 0.50, 0.51], metallic: 0.85, roughness: 0.36)
    static let speck = surface([0.46, 0.40, 0.32], metallic: 0.2, roughness: 0.5)
    static let ribbon = surface([0.03, 0.03, 0.032], roughness: 0.38)

    static let black = surface([0.17, 0.173, 0.18], metallic: 0.75, roughness: 0.36)
    static let pale = surface([0.72, 0.69, 0.64], metallic: 0.35, roughness: 0.5)

    /// The case once it's see-through.
    static let smoke = smoke(0.10)
    static let darkSmoke = smoke(0.17)
    static let faintSmoke = smoke(0.045)
    private static func smoke(_ opacity: Float) -> PhysicallyBasedMaterial {
        var material = surface([0.16, 0.165, 0.18], roughness: 0.25)
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        material.writesDepth = false
        // A strong reflection would lay a grey veil over the parts below.
        material.specular = .init(floatLiteral: 0.08)
        return material
    }
    static let darkPlastic = surface([0.055, 0.055, 0.06], roughness: 0.6)
    /// Holes and gaps. Unlit, because light that goes in doesn't come out.
    static let opening = UnlitMaterial(color: color([0.028, 0.028, 0.032]))

    /// A material that starts out as itself and glows with its temperature.
    static func heated(_ base: SIMD3<Double>, metallic: Float, roughness: Float, temperature: Double?, strength: Double = 1,
                       selected: Bool) -> PhysicallyBasedMaterial {
        guard let temperature else { return surface(base, metallic: metallic, roughness: roughness) }
        let heat = Thermal.rgb(temperature)
        // Parts keep their own look. Heat is a glow on top of it, strongest where it matters.
        let warmth = min(max((temperature - 42) / 48, 0), 1) * strength
        var material = surface(base + (heat * 0.6 - base) * 0.72 * warmth, metallic: metallic * Float(1 - 0.5 * warmth), roughness: roughness)
        material.emissiveColor = .init(color: color(heat))
        material.emissiveIntensity = Float(0.008 + 0.42 * warmth * warmth) + (selected ? 0.3 : 0)
        return material
    }
}
