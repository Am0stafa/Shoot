import Cocoa
import SwiftUI

enum BeautifyMode: Int {
    case window = 0   // macOS window chrome with traffic lights
    case rounded = 1  // just rounded corners, no title bar
}

/// Mesh gradient definition for macOS 15+ (3×3 grid of control points with colors)
struct MeshGradientDef {
    let width: Int   // always 3
    let height: Int  // always 3
    let points: [SIMD2<Float>]   // 9 points (row-major)
    let colors: [NSColor]        // 9 colors
}

struct BeautifyStyle {
    let stops: [(NSColor, CGFloat)]  // (color, location 0..1) — used for linear gradients & macOS 14 fallback
    let angle: CGFloat               // degrees, 0 = left→right, 90 = bottom→top
    let meshDef: MeshGradientDef?    // non-nil = mesh gradient (macOS 15+)

    init(stops: [(NSColor, CGFloat)], angle: CGFloat = 135) {
        self.stops = stops
        self.angle = angle
        self.meshDef = nil
    }

    init(stops: [(NSColor, CGFloat)], angle: CGFloat = 135, mesh: MeshGradientDef) {
        self.stops = stops
        self.angle = angle
        self.meshDef = mesh
    }
}

struct BeautifyConfig {
    var mode: BeautifyMode = .window
    var styleIndex: Int = 0
    var padding: CGFloat = 48       // 16..96
    var cornerRadius: CGFloat = 10  // 0..30
    var shadowRadius: CGFloat = 20  // 0..100
    var bgRadius: CGFloat = 8      // 0..30 (outer background corner radius)
    var isWindowSnap: Bool = false  // true = selection came from window snap, skip synthetic title bar
    /// A window snap's system shadow, in points, when the image carries one.
    /// Beautify then adds no shadow of its own and centers the window frame.
    var windowShadowInsets: WindowShadowInsets?
    var customBackgroundImage: NSImage?  // custom image background (nil = use gradient)
    var backgroundBlur: CGFloat = 0     // 0..50 blur radius for custom background
    /// When false, the padding stays clear and the existing shadow is the only
    /// thing behind the image. Defaults on so a saved beautify keeps its fill.
    var backgroundEnabled: Bool = true
    /// Pre-rendered CGImage of custom background (with blur applied). Set via `prepareBackgroundCache()`.
    var cachedBackgroundCGImage: CGImage?

    /// Whether a custom background image is active
    var isCustomBackground: Bool { customBackgroundImage != nil }

    /// `windowShadowInsets` when there is a shadow to lay out around.
    var systemShadowInsets: WindowShadowInsets? {
        guard let windowShadowInsets, !windowShadowInsets.isZero else { return nil }
        return windowShadowInsets
    }

    /// Pre-render the custom background image (with blur) into a CGImage for fast drawing.
    /// Call once when the image or blur changes, not on every draw.
    mutating func prepareBackgroundCache() {
        guard let bgImage = customBackgroundImage else {
            cachedBackgroundCGImage = nil
            return
        }
        var source = bgImage
        if backgroundBlur > 0,
           let cgImg = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let ciImage = CIImage(cgImage: cgImg)
            if let filter = CIFilter(name: "CIGaussianBlur") {
                filter.setValue(ciImage, forKey: kCIInputImageKey)
                filter.setValue(backgroundBlur, forKey: kCIInputRadiusKey)
                let ciCtx = CIContext()
                if let output = filter.outputImage,
                   let blurredCG = ciCtx.createCGImage(output, from: ciImage.extent) {
                    source = NSImage(cgImage: blurredCG, size: bgImage.size)
                }
            }
        }
        cachedBackgroundCGImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Convenience: the resolved style from styles array
    var style: BeautifyStyle {
        let count = BeautifyRenderer.styles.count
        let idx = ((styleIndex % count) + count) % count
        return BeautifyRenderer.styles[idx]
    }
}

class BeautifyRenderer {

    private static func meshStyle(points: [SIMD2<Float>], colors: [NSColor], fallbackStops: [(NSColor, CGFloat)], fallbackAngle: CGFloat = 135) -> BeautifyStyle {
        BeautifyStyle(
            stops: fallbackStops,
            angle: fallbackAngle,
            mesh: MeshGradientDef(width: 3, height: 3, points: points, colors: colors)
        )
    }

    static let styles: [BeautifyStyle] = {
        var s: [BeautifyStyle] = []

        // Mesh gradients — macOS 15+ only (18 = 3 rows of 6)
        // Bold colors, high contrast between neighbors, aggressive point displacement
        if #available(macOS 15.0, *) {
            let c = { (r: CGFloat, g: CGFloat, b: CGFloat) in NSColor(calibratedRed: r, green: g, blue: b, alpha: 1) }
            s.append(contentsOf: [
                // Row 1
                // Ultraviolet — vivid purple/magenta with electric blue
                meshStyle( points: [
                    SIMD2(0, 0),    SIMD2(0.7, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.3),  SIMD2(0.25, 0.7), SIMD2(1, 0.6),
                    SIMD2(0, 1),    SIMD2(0.65, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.55, 0.10, 0.95), c(0.80, 0.15, 0.80), c(1.0, 0.30, 0.55),
                    c(0.30, 0.15, 0.98), c(0.90, 0.40, 0.90), c(1.0, 0.50, 0.60),
                    c(0.15, 0.20, 0.95), c(0.50, 0.25, 0.95), c(0.85, 0.35, 0.70),
                ], fallbackStops: [
                    (c(0.55, 0.10, 0.95), 0), (c(0.90, 0.40, 0.90), 0.5), (c(0.85, 0.35, 0.70), 1),
                ]),
                // Inferno — hot pink/red smashing into orange/yellow
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.3, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.65), SIMD2(0.75, 0.35), SIMD2(1, 0.5),
                    SIMD2(0, 1),    SIMD2(0.4, 1),   SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.25, 0.40), c(1.0, 0.50, 0.20), c(1.0, 0.85, 0.25),
                    c(0.95, 0.15, 0.50), c(1.0, 0.65, 0.30), c(1.0, 0.90, 0.40),
                    c(0.85, 0.10, 0.35), c(1.0, 0.40, 0.25), c(1.0, 0.75, 0.20),
                ], fallbackStops: [
                    (c(1.0, 0.25, 0.40), 0), (c(1.0, 0.65, 0.30), 0.5), (c(1.0, 0.85, 0.25), 1),
                ]),
                // Deep Ocean — rich blue/teal with bright cyan burst
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.6, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.4),  SIMD2(0.3, 0.65), SIMD2(1, 0.55),
                    SIMD2(0, 1),    SIMD2(0.7, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.05, 0.15, 0.60), c(0.10, 0.40, 0.90), c(0.05, 0.20, 0.70),
                    c(0.08, 0.25, 0.75), c(0.20, 0.90, 0.95), c(0.10, 0.50, 0.85),
                    c(0.03, 0.10, 0.45), c(0.08, 0.35, 0.80), c(0.05, 0.18, 0.55),
                ], fallbackStops: [
                    (c(0.05, 0.15, 0.60), 0), (c(0.20, 0.90, 0.95), 0.5), (c(0.05, 0.18, 0.55), 1),
                ]),
                // Candy Floss — saturated pink/peach/lavender
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.45, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.6),  SIMD2(0.7, 0.4),  SIMD2(1, 0.55),
                    SIMD2(0, 1),    SIMD2(0.35, 1),  SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.60, 0.70), c(1.0, 0.75, 0.55), c(0.95, 0.55, 0.75),
                    c(0.95, 0.50, 0.80), c(1.0, 0.85, 0.70), c(0.80, 0.55, 0.95),
                    c(0.85, 0.45, 0.90), c(0.95, 0.70, 0.80), c(0.70, 0.50, 0.98),
                ], fallbackStops: [
                    (c(1.0, 0.60, 0.70), 0), (c(1.0, 0.85, 0.70), 0.5), (c(0.70, 0.50, 0.98), 1),
                ]),
                // Emerald Fire — vivid green clashing with hot orange
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.55, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.5),  SIMD2(0.25, 0.55), SIMD2(1, 0.4),
                    SIMD2(0, 1),    SIMD2(0.6, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.10, 0.85, 0.40), c(0.30, 0.95, 0.50), c(0.90, 0.75, 0.15),
                    c(0.05, 0.70, 0.35), c(0.60, 0.90, 0.30), c(1.0, 0.60, 0.15),
                    c(0.08, 0.55, 0.30), c(0.40, 0.80, 0.25), c(1.0, 0.45, 0.10),
                ], fallbackStops: [
                    (c(0.10, 0.85, 0.40), 0), (c(0.60, 0.90, 0.30), 0.5), (c(1.0, 0.45, 0.10), 1),
                ]),
                // Electric Dusk — neon pink/orange sunset over deep blue
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.5, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.35), SIMD2(0.65, 0.55), SIMD2(1, 0.4),
                    SIMD2(0, 1),    SIMD2(0.45, 1),  SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.50, 0.30), c(1.0, 0.35, 0.50), c(0.90, 0.25, 0.70),
                    c(1.0, 0.65, 0.20), c(0.85, 0.30, 0.60), c(0.45, 0.15, 0.80),
                    c(0.15, 0.10, 0.50), c(0.10, 0.12, 0.55), c(0.08, 0.08, 0.40),
                ], fallbackStops: [
                    (c(1.0, 0.50, 0.30), 0), (c(0.85, 0.30, 0.60), 0.5), (c(0.08, 0.08, 0.40), 1),
                ], fallbackAngle: 180),

                // Row 2
                // Plasma — magenta/cyan/yellow high-energy
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.25, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.7),  SIMD2(0.8, 0.3),  SIMD2(1, 0.5),
                    SIMD2(0, 1),    SIMD2(0.55, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.95, 0.20, 0.60), c(1.0, 0.50, 0.15), c(1.0, 0.90, 0.20),
                    c(0.70, 0.10, 0.90), c(0.20, 0.85, 0.85), c(0.50, 0.95, 0.40),
                    c(0.25, 0.15, 0.95), c(0.15, 0.60, 0.95), c(0.10, 0.90, 0.70),
                ], fallbackStops: [
                    (c(0.95, 0.20, 0.60), 0), (c(0.20, 0.85, 0.85), 0.5), (c(0.25, 0.15, 0.95), 1),
                ]),
                // Silk Storm — whites/grays with vivid color pockets
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.65, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.45), SIMD2(0.3, 0.6),  SIMD2(1, 0.55),
                    SIMD2(0, 1),    SIMD2(0.5, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.92, 0.90, 0.95), c(0.70, 0.80, 0.98), c(0.55, 0.60, 0.98),
                    c(0.95, 0.85, 0.88), c(0.85, 0.75, 0.95), c(0.50, 0.70, 0.95),
                    c(0.98, 0.92, 0.88), c(0.90, 0.82, 0.90), c(0.65, 0.75, 0.95),
                ], fallbackStops: [
                    (c(0.92, 0.90, 0.95), 0), (c(0.85, 0.75, 0.95), 0.5), (c(0.65, 0.75, 0.95), 1),
                ]),
                // Opal — orange/teal/violet iridescent clash
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.7, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.4),  SIMD2(0.25, 0.65), SIMD2(1, 0.5),
                    SIMD2(0, 1),    SIMD2(0.6, 1),   SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.60, 0.15), c(1.0, 0.85, 0.30), c(0.20, 0.90, 0.90),
                    c(0.95, 0.40, 0.40), c(0.65, 0.70, 0.95), c(0.15, 0.75, 0.95),
                    c(0.60, 0.15, 0.85), c(0.40, 0.35, 0.95), c(0.20, 0.55, 0.95),
                ], fallbackStops: [
                    (c(1.0, 0.60, 0.15), 0), (c(0.65, 0.70, 0.95), 0.5), (c(0.60, 0.15, 0.85), 1),
                ]),
                // Nebula — deep purple/blue with hot pink explosion
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.55, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.55), SIMD2(0.3, 0.4),  SIMD2(1, 0.65),
                    SIMD2(0, 1),    SIMD2(0.7, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.10, 0.05, 0.40), c(0.30, 0.08, 0.60), c(0.08, 0.15, 0.55),
                    c(0.50, 0.10, 0.65), c(1.0, 0.30, 0.55), c(0.15, 0.30, 0.80),
                    c(0.65, 0.15, 0.50), c(0.35, 0.20, 0.70), c(0.10, 0.40, 0.75),
                ], fallbackStops: [
                    (c(0.10, 0.05, 0.40), 0), (c(1.0, 0.30, 0.55), 0.5), (c(0.10, 0.40, 0.75), 1),
                ]),
                // Sunset Blaze — intense orange/red to deep indigo
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.5, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.35), SIMD2(0.4, 0.55), SIMD2(1, 0.4),
                    SIMD2(0, 1),    SIMD2(0.6, 1),   SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.85, 0.25), c(1.0, 0.55, 0.15), c(1.0, 0.30, 0.25),
                    c(1.0, 0.50, 0.10), c(0.90, 0.25, 0.40), c(0.55, 0.12, 0.60),
                    c(0.12, 0.08, 0.35), c(0.10, 0.06, 0.45), c(0.08, 0.05, 0.35),
                ], fallbackStops: [
                    (c(1.0, 0.85, 0.25), 0), (c(0.90, 0.25, 0.40), 0.5), (c(0.08, 0.05, 0.35), 1),
                ], fallbackAngle: 180),
                // Lagoon — vivid teal/cyan/deep blue tropical
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.4, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.5),  SIMD2(0.7, 0.6),  SIMD2(1, 0.45),
                    SIMD2(0, 1),    SIMD2(0.35, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.10, 0.95, 0.70), c(0.20, 0.95, 0.90), c(0.15, 0.65, 0.98),
                    c(0.05, 0.80, 0.55), c(0.15, 0.90, 0.85), c(0.25, 0.50, 0.95),
                    c(0.03, 0.55, 0.40), c(0.08, 0.70, 0.65), c(0.10, 0.35, 0.85),
                ], fallbackStops: [
                    (c(0.10, 0.95, 0.70), 0), (c(0.15, 0.90, 0.85), 0.5), (c(0.10, 0.35, 0.85), 1),
                ]),

                // Row 3 — maximum drama
                // Molten Core — black with searing orange/white-hot center
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.6, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.5),  SIMD2(0.35, 0.45), SIMD2(1, 0.6),
                    SIMD2(0, 1),    SIMD2(0.5, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.08, 0.05, 0.05), c(0.20, 0.05, 0.02), c(0.10, 0.03, 0.05),
                    c(0.30, 0.08, 0.02), c(1.0, 0.70, 0.15), c(0.45, 0.10, 0.03),
                    c(0.05, 0.03, 0.03), c(0.85, 0.35, 0.05), c(0.08, 0.04, 0.04),
                ], fallbackStops: [
                    (c(0.08, 0.05, 0.05), 0), (c(1.0, 0.70, 0.15), 0.5), (c(0.08, 0.04, 0.04), 1),
                ]),
                // Aurora Borealis — green/cyan curtains over dark sky
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.35, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.6),  SIMD2(0.75, 0.35), SIMD2(1, 0.55),
                    SIMD2(0, 1),    SIMD2(0.45, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.05, 0.90, 0.50), c(0.10, 0.95, 0.80), c(0.20, 0.70, 0.95),
                    c(0.08, 0.70, 0.40), c(0.15, 0.85, 0.70), c(0.30, 0.50, 0.90),
                    c(0.03, 0.08, 0.18), c(0.05, 0.10, 0.25), c(0.04, 0.06, 0.20),
                ], fallbackStops: [
                    (c(0.05, 0.90, 0.50), 0), (c(0.15, 0.85, 0.70), 0.5), (c(0.04, 0.06, 0.20), 1),
                ], fallbackAngle: 180),
                // Prism Burst — rainbow refraction: every color at full saturation
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.3, 0),   SIMD2(1, 0),
                    SIMD2(0, 0.55), SIMD2(0.7, 0.5),  SIMD2(1, 0.45),
                    SIMD2(0, 1),    SIMD2(0.4, 1),   SIMD2(1, 1),
                ], colors: [
                    c(0.20, 0.40, 1.0),  c(1.0, 0.60, 0.10), c(1.0, 0.25, 0.50),
                    c(0.10, 0.85, 0.70), c(1.0, 0.95, 0.50), c(0.90, 0.20, 0.80),
                    c(0.15, 0.90, 0.35), c(0.95, 0.80, 0.15), c(0.60, 0.10, 0.95),
                ], fallbackStops: [
                    (c(0.20, 0.40, 1.0), 0), (c(1.0, 0.95, 0.50), 0.5), (c(0.60, 0.10, 0.95), 1),
                ]),
                // Velvet Night — dark burgundy/plum with rose-gold glow
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.55, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.55), SIMD2(0.3, 0.4),  SIMD2(1, 0.5),
                    SIMD2(0, 1),    SIMD2(0.65, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.25, 0.05, 0.15), c(0.40, 0.08, 0.20), c(0.30, 0.06, 0.25),
                    c(0.35, 0.10, 0.18), c(0.95, 0.65, 0.50), c(0.45, 0.12, 0.35),
                    c(0.20, 0.05, 0.15), c(0.60, 0.30, 0.30), c(0.25, 0.08, 0.22),
                ], fallbackStops: [
                    (c(0.25, 0.05, 0.15), 0), (c(0.95, 0.65, 0.50), 0.5), (c(0.25, 0.08, 0.22), 1),
                ]),
                // Cosmic Reef — deep space with teal/coral/gold nebula clouds
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.65, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.4),  SIMD2(0.25, 0.65), SIMD2(1, 0.55),
                    SIMD2(0, 1),    SIMD2(0.55, 1),  SIMD2(1, 1),
                ], colors: [
                    c(0.06, 0.04, 0.20), c(0.15, 0.60, 0.70), c(0.08, 0.08, 0.30),
                    c(0.90, 0.45, 0.30), c(0.10, 0.10, 0.25), c(0.20, 0.50, 0.80),
                    c(1.0, 0.80, 0.25),  c(0.06, 0.06, 0.22), c(0.12, 0.35, 0.65),
                ], fallbackStops: [
                    (c(0.06, 0.04, 0.20), 0), (c(0.90, 0.45, 0.30), 0.4), (c(1.0, 0.80, 0.25), 1),
                ]),
                // Ember Glow — searing warm gradient: gold/coral/crimson
                meshStyle(points: [
                    SIMD2(0, 0),    SIMD2(0.45, 0),  SIMD2(1, 0),
                    SIMD2(0, 0.6),  SIMD2(0.7, 0.4),  SIMD2(1, 0.5),
                    SIMD2(0, 1),    SIMD2(0.35, 1),  SIMD2(1, 1),
                ], colors: [
                    c(1.0, 0.85, 0.35), c(1.0, 0.65, 0.25), c(1.0, 0.50, 0.30),
                    c(1.0, 0.55, 0.20), c(0.95, 0.40, 0.35), c(0.90, 0.30, 0.45),
                    c(0.80, 0.20, 0.25), c(0.90, 0.30, 0.30), c(0.75, 0.15, 0.40),
                ], fallbackStops: [
                    (c(1.0, 0.85, 0.35), 0), (c(0.95, 0.40, 0.35), 0.5), (c(0.75, 0.15, 0.40), 1),
                ]),
            ])
        }

        // Linear gradients
        s.append(contentsOf: [
            // Warm / sunset / orange
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 1.00, green: 0.60, blue: 0.15, alpha: 1), 0),
                (NSColor(calibratedRed: 0.98, green: 0.35, blue: 0.30, alpha: 1), 0.45),
                (NSColor(calibratedRed: 0.85, green: 0.18, blue: 0.45, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.98, green: 0.82, blue: 0.68, alpha: 1), 0),
                (NSColor(calibratedRed: 0.95, green: 0.60, blue: 0.55, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.90, green: 0.25, blue: 0.10, alpha: 1), 0),
                (NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.05, alpha: 1), 0.5),
                (NSColor(calibratedRed: 1.00, green: 0.85, blue: 0.20, alpha: 1), 1),
            ], angle: 135),

            // Blues / cool
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.10, green: 0.70, blue: 0.95, alpha: 1), 0),
                (NSColor(calibratedRed: 0.22, green: 0.40, blue: 0.90, alpha: 1), 0.55),
                (NSColor(calibratedRed: 0.35, green: 0.20, blue: 0.80, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.72, green: 0.90, blue: 0.98, alpha: 1), 0),
                (NSColor(calibratedRed: 0.50, green: 0.75, blue: 0.95, alpha: 1), 1),
            ], angle: 160),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.05, green: 0.15, blue: 0.55, alpha: 1), 0),
                (NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.85, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.30, green: 0.60, blue: 0.95, alpha: 1), 1),
            ], angle: 150),

            // Pink / purple / vibrant
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.98, green: 0.40, blue: 0.55, alpha: 1), 0),
                (NSColor(calibratedRed: 0.90, green: 0.30, blue: 0.70, alpha: 1), 0.4),
                (NSColor(calibratedRed: 0.60, green: 0.25, blue: 0.90, alpha: 1), 0.75),
                (NSColor(calibratedRed: 0.35, green: 0.30, blue: 0.95, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.95, green: 0.25, blue: 0.45, alpha: 1), 0),
                (NSColor(calibratedRed: 0.92, green: 0.50, blue: 0.55, alpha: 1), 1),
            ], angle: 150),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.75, green: 0.65, blue: 0.95, alpha: 1), 0),
                (NSColor(calibratedRed: 0.90, green: 0.78, blue: 0.98, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.98, green: 0.20, blue: 0.60, alpha: 1), 0),
                (NSColor(calibratedRed: 0.90, green: 0.50, blue: 0.15, alpha: 1), 0.3),
                (NSColor(calibratedRed: 0.20, green: 0.90, blue: 0.60, alpha: 1), 0.6),
                (NSColor(calibratedRed: 0.25, green: 0.50, blue: 0.98, alpha: 1), 1),
            ], angle: 135),

            // Greens / nature
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.05, green: 0.45, blue: 0.30, alpha: 1), 0),
                (NSColor(calibratedRed: 0.10, green: 0.60, blue: 0.40, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.30, green: 0.80, blue: 0.50, alpha: 1), 1),
            ], angle: 150),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.10, green: 0.75, blue: 0.50, alpha: 1), 0),
                (NSColor(calibratedRed: 0.15, green: 0.55, blue: 0.80, alpha: 1), 0.35),
                (NSColor(calibratedRed: 0.40, green: 0.30, blue: 0.85, alpha: 1), 0.65),
                (NSColor(calibratedRed: 0.70, green: 0.25, blue: 0.75, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.55, green: 0.90, blue: 0.20, alpha: 1), 0),
                (NSColor(calibratedRed: 0.30, green: 0.75, blue: 0.35, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.15, green: 0.60, blue: 0.45, alpha: 1), 1),
            ], angle: 135),

            // Multicolor / dreamy
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.55, green: 0.85, blue: 0.98, alpha: 1), 0),
                (NSColor(calibratedRed: 0.75, green: 0.60, blue: 0.95, alpha: 1), 0.35),
                (NSColor(calibratedRed: 0.95, green: 0.45, blue: 0.70, alpha: 1), 0.7),
                (NSColor(calibratedRed: 0.98, green: 0.55, blue: 0.40, alpha: 1), 1),
            ], angle: 150),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.95, green: 0.30, blue: 0.30, alpha: 1), 0),
                (NSColor(calibratedRed: 0.95, green: 0.70, blue: 0.20, alpha: 1), 0.25),
                (NSColor(calibratedRed: 0.30, green: 0.85, blue: 0.40, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.30, green: 0.60, blue: 0.95, alpha: 1), 0.75),
                (NSColor(calibratedRed: 0.70, green: 0.30, blue: 0.90, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.15, green: 0.10, blue: 0.35, alpha: 1), 0),
                (NSColor(calibratedRed: 0.45, green: 0.20, blue: 0.60, alpha: 1), 0.4),
                (NSColor(calibratedRed: 0.85, green: 0.40, blue: 0.50, alpha: 1), 0.7),
                (NSColor(calibratedRed: 0.95, green: 0.70, blue: 0.40, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.40, green: 0.90, blue: 0.85, alpha: 1), 0),
                (NSColor(calibratedRed: 0.50, green: 0.65, blue: 0.98, alpha: 1), 0.35),
                (NSColor(calibratedRed: 0.80, green: 0.50, blue: 0.95, alpha: 1), 0.65),
                (NSColor(calibratedRed: 0.95, green: 0.60, blue: 0.80, alpha: 1), 1),
            ], angle: 120),

            // Dark / moody
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.15, alpha: 1), 0),
                (NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.30, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.20, green: 0.15, blue: 0.45, alpha: 1), 1),
            ], angle: 150),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.02, green: 0.05, blue: 0.12, alpha: 1), 0),
                (NSColor(calibratedRed: 0.05, green: 0.15, blue: 0.30, alpha: 1), 0.4),
                (NSColor(calibratedRed: 0.10, green: 0.35, blue: 0.50, alpha: 1), 0.75),
                (NSColor(calibratedRed: 0.15, green: 0.50, blue: 0.55, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.03, green: 0.03, blue: 0.03, alpha: 1), 0),
                (NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.15, alpha: 1), 1),
            ], angle: 135),

            // Clean / neutral / light
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.96, green: 0.96, blue: 0.97, alpha: 1), 0),
                (NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.93, alpha: 1), 1),
            ], angle: 160),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.90, alpha: 1), 0),
                (NSColor(calibratedRed: 0.95, green: 0.90, blue: 0.80, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.30, green: 0.35, blue: 0.42, alpha: 1), 0),
                (NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.58, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.60, green: 0.65, blue: 0.72, alpha: 1), 1),
            ], angle: 135),
            BeautifyStyle(stops: [
                (NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.18, alpha: 1), 0),
                (NSColor(calibratedRed: 0.25, green: 0.25, blue: 0.30, alpha: 1), 0.5),
                (NSColor(calibratedRed: 0.35, green: 0.35, blue: 0.40, alpha: 1), 1),
            ], angle: 150),
        ])

        // Extra non-mesh gradients
        let c = { (r: CGFloat, g: CGFloat, b: CGFloat) in NSColor(calibratedRed: r, green: g, blue: b, alpha: 1) }
        s.append(contentsOf: [
            BeautifyStyle(stops: [(c(0.0, 0.6, 0.4), 0), (c(0.1, 0.85, 0.6), 0.5), (c(0.0, 0.5, 0.3), 1)], angle: 135),
            BeautifyStyle(stops: [(c(0.7, 0.1, 0.2), 0), (c(0.9, 0.2, 0.3), 0.5), (c(0.55, 0.05, 0.15), 1)], angle: 150),
            BeautifyStyle(stops: [(c(0.1, 0.15, 0.5), 0), (c(0.2, 0.3, 0.75), 0.5), (c(0.05, 0.1, 0.4), 1)], angle: 120),
            BeautifyStyle(stops: [(c(0.85, 0.75, 0.55), 0), (c(0.95, 0.88, 0.7), 0.5), (c(0.75, 0.65, 0.45), 1)], angle: 135),
            BeautifyStyle(stops: [(c(0.95, 0.95, 0.95), 0), (c(1.0, 1.0, 1.0), 0.5), (c(0.92, 0.92, 0.92), 1)], angle: 180),
            BeautifyStyle(stops: [(c(0.05, 0.05, 0.05), 0), (c(0.12, 0.12, 0.12), 0.5), (c(0.0, 0.0, 0.0), 1)], angle: 180),
        ])

        return s
    }()

    // MARK: - Render

    private static let titleBarHeight: CGFloat = 28

    static func render(image: NSImage, config: BeautifyConfig) -> NSImage {
        let content = contentRect(forImageSize: image.size, config: config)
        guard let canvas = BeautifyCanvas(
            for: image, size: canvasSize(forImageSize: image.size, config: config), content: content)
        else { return image }
        return canvas.image {
            if config.backgroundEnabled {
                drawGradientBackground(in: canvas.bounds, config: config, context: canvas.context,
                                       prerenderedMesh: mesh(for: canvas, config: config))
            }
            // Snapped windows carry the native chrome and corners already.
            if config.isWindowSnap {
                drawSnappedWindow(on: canvas, config: config)
            } else if config.mode == .window {
                drawWindow(on: canvas, config: config)
            } else {
                drawRounded(on: canvas, config: config)
            }
        } ?? image
    }

    /// The mesh at the canvas's pixel size. It is smooth, so a long scroll
    /// capture stretches a smaller one instead of asking for one no GPU draws.
    private static func mesh(for canvas: BeautifyCanvas, config: BeautifyConfig) -> CGImage? {
        let width = canvas.bounds.width * canvas.scale.width
        let height = canvas.bounds.height * canvas.scale.height
        let fit = min(1, 4096 / max(width, height))
        return prerenderBackground(config: config, width: Int(width * fit), height: Int(height * fit))
    }

    private static func canvasSize(forImageSize size: NSSize, config: BeautifyConfig) -> NSSize {
        if config.isWindowSnap, let insets = config.systemShadowInsets {
            return shadowedWindowCanvas(
                imageRect: NSRect(origin: .zero, size: size), insets: insets, padding: config.padding).size
        }
        let titleBar = config.mode == .window && !config.isWindowSnap ? titleBarHeight : 0
        return NSSize(width: size.width + config.padding * 2, height: size.height + titleBar + config.padding * 2)
    }

    /// Where `render(image:config:)` draws the source image inside its output.
    /// Every style insets it by the padding; the window style's title bar sits
    /// above it, so the content is not centered in that output.
    static func contentRect(forImageSize size: NSSize, config: BeautifyConfig) -> NSRect {
        if config.isWindowSnap, let insets = config.systemShadowInsets {
            let imageRect = NSRect(origin: .zero, size: size)
            let canvas = shadowedWindowCanvas(imageRect: imageRect, insets: insets, padding: config.padding)
            return imageRect.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
        }
        return NSRect(x: config.padding, y: config.padding, width: size.width, height: size.height)
    }

    /// The canvas around a window snap that carries its system shadow, in the
    /// space of `imageRect` (where the shadowed image lies). Each axis gets the
    /// padding plus the larger of its two shadow insets, so the window frame is
    /// centered and the shadow, deeper below than above, is never clipped.
    static func shadowedWindowCanvas(
        imageRect: NSRect, insets: WindowShadowInsets, padding: CGFloat
    ) -> NSRect {
        insets.inset(imageRect).insetBy(
            dx: -(padding + max(insets.left, insets.right)),
            dy: -(padding + max(insets.top, insets.bottom)))
    }

    static func shadowAlpha(for radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        let t = min(max(radius / 100, 0), 1)
        return 0.42 + t * 0.38
    }

    static func contactShadowAlpha(for radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        let t = min(max(radius / 100, 0), 1)
        return 0.20 + t * 0.30
    }

    static func shadowOffset(for radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        return min(4 + radius * 0.35, 18)
    }

    static func contactShadowOffset(for radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        return min(2 + radius * 0.12, 10)
    }

    static func contactShadowBlur(for radius: CGFloat) -> CGFloat {
        guard radius > 0 else { return 0 }
        return min(4 + radius * 0.18, 16)
    }

    /// `pixelsPerPoint` is for drawing into a bitmap: its shadows are measured
    /// in pixels, a view's in points.
    static func drawShadowedPath(_ path: NSBezierPath, radius: CGFloat, pixelsPerPoint: CGFloat = 1) {
        guard radius > 0 else { return }

        // Used by window mode, where the caster IS the opaque light window body,
        // so a white fill matches the window's own edge. (Plain mode casts the
        // shadow from the screenshot's rounded alpha instead, so there is no
        // caster rim at all.)
        NSGraphicsContext.saveGraphicsState()
        let contact = NSShadow()
        contact.shadowColor = NSColor.black.withAlphaComponent(contactShadowAlpha(for: radius))
        contact.shadowBlurRadius = contactShadowBlur(for: radius) * pixelsPerPoint
        contact.shadowOffset = NSSize(width: 0, height: -contactShadowOffset(for: radius) * pixelsPerPoint)
        contact.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        let ambient = NSShadow()
        ambient.shadowColor = NSColor.black.withAlphaComponent(shadowAlpha(for: radius))
        ambient.shadowBlurRadius = radius * pixelsPerPoint
        ambient.shadowOffset = NSSize(width: 0, height: -shadowOffset(for: radius) * pixelsPerPoint)
        ambient.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The mesh gradient at a given size. Drawing handlers of an NSImage need it ahead of time:
    /// SwiftUI's ImageRenderer is @MainActor-isolated, their closure is not.
    static func prerenderBackground(config: BeautifyConfig, width: Int, height: Int) -> CGImage? {
        if config.isCustomBackground { return nil }
        let style = config.style
        if #available(macOS 15.0, *), let mesh = style.meshDef {
            return renderMeshGradient(mesh, width: width, height: height)
        }
        return nil
    }

    /// Draw just the background gradient (or custom image) into a rect (for live overlay preview).
    /// Pass `prerenderedMesh` from `prerenderBackground()` when calling from inside an NSImage drawing handler.
    static func drawGradientBackground(in rect: NSRect, config: BeautifyConfig, context: CGContext, prerenderedMesh: CGImage? = nil) {
        // Custom image background
        if config.isCustomBackground {
            // Use pre-rendered CGImage if available (fast path for live preview)
            if let cached = config.cachedBackgroundCGImage {
                let imgW = CGFloat(cached.width)
                let imgH = CGFloat(cached.height)
                let scaleX = rect.width / imgW
                let scaleY = rect.height / imgH
                let fillScale = max(scaleX, scaleY)
                let drawW = imgW * fillScale
                let drawH = imgH * fillScale
                let drawRect = CGRect(
                    x: rect.minX + (rect.width - drawW) / 2,
                    y: rect.minY + (rect.height - drawH) / 2,
                    width: drawW, height: drawH)
                context.saveGState()
                context.clip(to: rect)
                context.draw(cached, in: drawRect)
                context.restoreGState()
                return
            }
            // Fallback: no cache (e.g. final render), process from NSImage
            if let bgImage = config.customBackgroundImage {
                var imageToDraw = bgImage
                if config.backgroundBlur > 0, let cgImg = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let ciImage = CIImage(cgImage: cgImg)
                    if let filter = CIFilter(name: "CIGaussianBlur") {
                        filter.setValue(ciImage, forKey: kCIInputImageKey)
                        filter.setValue(config.backgroundBlur, forKey: kCIInputRadiusKey)
                        let ciCtx = CIContext()
                        if let output = filter.outputImage,
                           let blurredCG = ciCtx.createCGImage(output, from: ciImage.extent) {
                            imageToDraw = NSImage(cgImage: blurredCG, size: bgImage.size)
                        }
                    }
                }
                let imgSize = imageToDraw.size
                let scaleX = rect.width / imgSize.width
                let scaleY = rect.height / imgSize.height
                let fillScale = max(scaleX, scaleY)
                let drawW = imgSize.width * fillScale
                let drawH = imgSize.height * fillScale
                let drawRect = NSRect(
                    x: rect.minX + (rect.width - drawW) / 2,
                    y: rect.minY + (rect.height - drawH) / 2,
                    width: drawW, height: drawH)
                context.saveGState()
                context.clip(to: rect)
                imageToDraw.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1.0)
                context.restoreGState()
                return
            }
        }

        // Use pre-rendered mesh gradient if provided
        if let meshImage = prerenderedMesh {
            context.draw(meshImage, in: rect)
            return
        }

        let style = config.style

        // Mesh gradient path (macOS 15+) — only reached from callers that don't pre-render (e.g. overlay preview)
        if #available(macOS 15.0, *), let mesh = style.meshDef {
            if let cgImage = renderMeshGradient(mesh, width: Int(rect.width), height: Int(rect.height)) {
                context.draw(cgImage, in: rect)
                return
            }
        }

        // Linear gradient fallback
        let colors = style.stops.map { $0.0.cgColor } as CFArray
        var locations = style.stops.map { $0.1 }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!

        guard let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: &locations) else { return }

        // Convert angle (degrees) to start/end points within the rect
        let radians = style.angle * .pi / 180
        let dx = cos(radians)
        let dy = sin(radians)
        let cx = rect.midX
        let cy = rect.midY
        // Project to rect edges
        let halfW = rect.width / 2
        let halfH = rect.height / 2
        let scale = max(abs(dx) > 0.001 ? halfW / abs(dx) : .greatestFiniteMagnitude,
                        abs(dy) > 0.001 ? halfH / abs(dy) : .greatestFiniteMagnitude)
        let len = min(scale, hypot(halfW, halfH))
        let start = CGPoint(x: cx - dx * len, y: cy - dy * len)
        let end = CGPoint(x: cx + dx * len, y: cy + dy * len)

        context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// Render a SwiftUI MeshGradient offscreen into a CGImage (macOS 15+).
    /// Must be called from the main thread (uses SwiftUI ImageRenderer).
    @available(macOS 15.0, *)
    static func renderMeshGradient(_ mesh: MeshGradientDef, width: Int, height: Int) -> CGImage? {
        let w = max(width, 1)
        let h = max(height, 1)

        let swiftUIColors = mesh.colors.map { Color(nsColor: $0) }
        let view = MeshGradient(
            width: mesh.width,
            height: mesh.height,
            points: mesh.points,
            colors: swiftUIColors
        )
        .frame(width: CGFloat(w), height: CGFloat(h))

        return MainActor.assumeIsolated {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1.0
            return renderer.cgImage
        }
    }

    /// Render a mesh gradient swatch for the picker (cached-friendly small size)
    @available(macOS 15.0, *)
    static func renderMeshSwatch(_ mesh: MeshGradientDef, size: CGFloat) -> NSImage? {
        guard let cgImage = renderMeshGradient(mesh, width: Int(size * 2), height: Int(size * 2)) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    // MARK: - Window mode (macOS title bar chrome)

    private static func drawWindow(on canvas: BeautifyCanvas, config: BeautifyConfig) {
        let context = canvas.context
        var windowRect = canvas.content
        windowRect.size.height += titleBarHeight
        let outline = NSBezierPath(roundedRect: windowRect, xRadius: config.cornerRadius, yRadius: config.cornerRadius)

        drawShadowedPath(outline, radius: config.shadowRadius, pixelsPerPoint: canvas.scale.height)

        // Draw window background clipped
        context.saveGState()
        outline.addClip()

        NSColor(white: 0.97, alpha: 1.0).setFill()
        NSBezierPath(rect: windowRect).fill()

        // Title bar
        let titleBarRect = NSRect(x: windowRect.minX, y: windowRect.maxY - titleBarHeight,
                                  width: windowRect.width, height: titleBarHeight)
        NSColor(white: 0.94, alpha: 1.0).setFill()
        NSBezierPath(rect: titleBarRect).fill()

        // Separator
        NSColor(white: 0.82, alpha: 1.0).setFill()
        NSBezierPath(rect: NSRect(x: windowRect.minX, y: titleBarRect.minY - 0.5,
                                  width: windowRect.width, height: 0.5)).fill()

        // Traffic lights
        let buttonY = titleBarRect.midY
        let buttonRadius: CGFloat = 6
        let buttonStartX = windowRect.minX + 14
        let buttonSpacing: CGFloat = 20

        let trafficLights: [(NSColor, NSColor)] = [
            (NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.35, alpha: 1.0),
             NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.22, alpha: 1.0)),
            (NSColor(calibratedRed: 1.0, green: 0.75, blue: 0.25, alpha: 1.0),
             NSColor(calibratedRed: 0.85, green: 0.60, blue: 0.15, alpha: 1.0)),
            (NSColor(calibratedRed: 0.30, green: 0.80, blue: 0.35, alpha: 1.0),
             NSColor(calibratedRed: 0.20, green: 0.65, blue: 0.25, alpha: 1.0)),
        ]

        for (i, (fill, ring)) in trafficLights.enumerated() {
            let cx = buttonStartX + CGFloat(i) * buttonSpacing
            let circleRect = NSRect(x: cx - buttonRadius, y: buttonY - buttonRadius, width: buttonRadius * 2, height: buttonRadius * 2)
            fill.setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            ring.setStroke()
            let border = NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 0.5
            border.stroke()
        }

        canvas.drawCapture()
        context.restoreGState()
    }

    // MARK: - Snapped window mode (native window chrome, no synthetic title bar)

    /// The image already contains the native window chrome (title bar, traffic
    /// lights, rounded corners), and maybe its system shadow. Only an image
    /// without that gets a drop shadow, cast by the window's own alpha.
    private static func drawSnappedWindow(on canvas: BeautifyCanvas, config: BeautifyConfig) {
        let radius = config.shadowRadius
        if radius > 0, config.systemShadowInsets == nil {
            canvas.context.saveGState()
            canvas.setShadow(offset: contactShadowOffset(for: radius), blur: contactShadowBlur(for: radius),
                             alpha: contactShadowAlpha(for: radius))
            canvas.drawCapture()
            canvas.setShadow(offset: shadowOffset(for: radius), blur: radius, alpha: shadowAlpha(for: radius))
            canvas.drawCapture()
            canvas.context.restoreGState()
        }
        canvas.drawCapture()
    }

    // MARK: - Rounded mode (just rounded corners, no title bar)

    /// Casts the drop shadow from the image's OWN rounded edge — no separate
    /// opaque caster fill. This avoids the thin rim that the fill-a-rounded-rect
    /// approach leaves around the screenshot (a white/black hairline at the
    /// rounded edge with shadow > 0).
    ///
    /// Technique: each shadow pass sets the CG shadow, opens a transparency
    /// layer, draws the rounded image into it, and closes the layer — so the
    /// shadow emanates from the composited rounded alpha exactly. A final pass
    /// draws the image with no shadow (crisp).
    private static func drawRounded(on canvas: BeautifyCanvas, config: BeautifyConfig) {
        let context = canvas.context
        let outline = NSBezierPath(
            roundedRect: canvas.content, xRadius: config.cornerRadius, yRadius: config.cornerRadius)
        func drawRoundedCapture() {
            context.saveGState()
            outline.addClip()
            canvas.drawCapture()
            context.restoreGState()
        }

        let radius = config.shadowRadius
        if radius > 0 {
            // Ambient, then contact (tighter) shadow
            for (offset, blur, alpha) in [
                (shadowOffset(for: radius), radius, shadowAlpha(for: radius)),
                (contactShadowOffset(for: radius), contactShadowBlur(for: radius), contactShadowAlpha(for: radius)),
            ] {
                context.saveGState()
                canvas.setShadow(offset: offset, blur: blur, alpha: alpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                drawRoundedCapture()
                context.endTransparencyLayer()
                context.restoreGState()
            }
        }

        // Crisp image on top, no shadow.
        drawRoundedCapture()
    }
}

/// The bitmap a beautified capture is drawn into: the capture's pixels one to
/// one and in its color space, everything around it at the same scale. An image
/// drawn on demand is rasterized at the main screen's scale instead, which
/// halved a Retina capture beside a 1x monitor.
private struct BeautifyCanvas {
    let context: CGContext
    /// The canvas and the capture's place in it, in points.
    let bounds: NSRect
    let content: NSRect
    /// Pixels per point.
    let scale: CGSize
    private let source: CGImage

    init?(for image: NSImage, size: NSSize, content: NSRect) {
        guard image.size.width > 0, image.size.height > 0, let source = image.backingCGImage else { return nil }
        let scale = CGSize(width: CGFloat(source.width) / image.size.width,
                           height: CGFloat(source.height) / image.size.height)
        let width = (size.width * scale.width).rounded()
        let height = (size.height * scale.height).rounded()
        guard let context = CGContext(
            data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
            space: source.rgbaContextColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale.width, y: scale.height)
        self.context = context
        self.source = source
        self.scale = scale
        bounds = NSRect(x: 0, y: 0, width: width / scale.width, height: height / scale.height)
        // From whole pixel to whole pixel, or the capture would be resampled.
        self.content = NSRect(x: (content.minX * scale.width).rounded() / scale.width,
                              y: (content.minY * scale.height).rounded() / scale.height,
                              width: image.size.width, height: image.size.height)
    }

    func drawCapture() {
        context.saveGState()
        context.interpolationQuality = .none
        context.draw(source, in: content)
        context.restoreGState()
    }

    /// Draws what follows with a shadow under it. A bitmap's shadows are
    /// measured in pixels, whatever its coordinate system.
    func setShadow(offset: CGFloat, blur: CGFloat, alpha: CGFloat) {
        context.setShadow(offset: CGSize(width: 0, height: -offset * scale.height), blur: blur * scale.height,
                          color: NSColor.black.withAlphaComponent(alpha).cgColor)
    }

    /// Runs AppKit drawing on the canvas and returns the result.
    func image(drawing draw: () -> Void) -> NSImage? {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage().map { NSImage(cgImage: $0, size: bounds.size) }
    }
}
