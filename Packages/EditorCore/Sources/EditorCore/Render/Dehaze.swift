import CoreImage

/// Dehaze, after the dark channel prior (He, Sun and Tang 2009), as darktable's haze
/// removal and RawTherapee's dehaze do it.
///
/// In a clear photo, every small patch has something nearly black in some channel:
/// a shadow, a deep color. Haze is light the air adds on its way, so where a patch's
/// darkest channel is bright, that's the haze. The steps:
///
/// 1. The **dark channel**: each pixel's darkest channel, then the darkest of those
///    around it (a minimum filter).
/// 2. The **airlight** (the haze's own color): the photo's color where the dark
///    channel is brightest.
/// 3. The **haze** at each pixel: the dark channel of the photo divided by the
///    airlight, refined with a guided filter that follows the photo's edges, so
///    nothing halos where a sky meets a roof.
/// 4. Positive amounts take the haze out: (photo − airlight) / transmission + airlight,
///    with the transmission never so low that a channel would go below black.
///    Negative amounts add a veil of the airlight's color, thickest where there's haze
///    already.
///
/// Haze is broad, so steps 1 to 3 run on a copy at most `workingLongEdge` pixels long
/// (from the presence guide when there is one), and only the last step at full size.
/// One working size makes previews and exports alike. The old dehaze took the haze
/// from a blur of the darkest channel, an average rather than a minimum, with a fixed
/// airlight, so at +25 it turned 5 to 9% of a photo black.
enum Dehaze {
    static let workingLongEdge: CGFloat = 512
    /// Fractions of the working copy's long edge: the dark channel's patch radius, and
    /// the guided filter's.
    static let patchRadius = 0.012, guideRadius = 0.04
    /// The guided filter's regularization, on gamma-encoded brightness.
    static let epsilon = 1e-3

    static func apply(_ image: CIImage, amount: Double, guide: CIImage?) -> CIImage {
        let extent = image.extent
        guard amount != 0, extent.width >= 1, extent.height >= 1, extent.width.isFinite, extent.height.isFinite else { return image }
        let haze = estimate(guide ?? image)
        // The refined haze's coefficients, stretched over the frame.
        let w = haze.coefficients.extent
        let coefficients = haze.coefficients.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / w.width, y: extent.height / w.height)
                .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)
        return compiled.apply.apply(extent: extent, arguments: [image, coefficients, haze.airlight, Float(amount)]) ?? image
    }

    /// The airlight (an infinite single color, in linear P3 times its weight in alpha),
    /// and the guided filter's coefficients (a, b) on the working copy, which start at
    /// the origin.
    static func estimate(_ source: CIImage) -> (airlight: CIImage, coefficients: CIImage) {
        let se = source.extent
        let scale = min(1, workingLongEdge / max(se.width, se.height))
        let size = CGSize(width: max((se.width * scale).rounded(), 1), height: max((se.height * scale).rounded(), 1))
        let rect = CGRect(origin: .zero, size: size)
        var small = source.transformed(by: CGAffineTransform(translationX: -se.minX, y: -se.minY))
        if scale < 1 {
            small = small.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        }
        small = small.cropped(to: rect)
        let long = Double(max(size.width, size.height))
        let patch = max(long * patchRadius, 1), radius = max(long * guideRadius, 2)

        func minimum(_ image: CIImage) -> CIImage {
            image.clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: patch]).cropped(to: rect)
        }
        func box(_ image: CIImage) -> CIImage {
            image.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: rect)
        }
        let vector = CIVector(cgRect: rect)

        let dark = minimum(compiled.darkest.apply(extent: rect, arguments: [small]) ?? small)
        let brightest = dark.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: vector]).clampedToExtent()
        let weighted = compiled.airlightWeight.apply(extent: rect, arguments: [small, dark, brightest]) ?? small
        let airlight = weighted.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: vector]).clampedToExtent()
        let haze = minimum(compiled.normalizedDarkest.apply(extent: rect, arguments: [small, airlight]) ?? small)
        let moments = box(compiled.guideMoments.apply(extent: rect, arguments: [small, haze]) ?? small)
        let coefficients = box(compiled.guideCoefficients.apply(extent: rect, arguments: [moments, Float(epsilon)]) ?? moments)
        return (airlight, coefficients)
    }

    // MARK: Kernels

    struct Compiled: @unchecked Sendable {
        let darkest: CIColorKernel
        let airlightWeight: CIColorKernel
        let normalizedDarkest: CIColorKernel
        let guideMoments: CIColorKernel
        let guideCoefficients: CIColorKernel
        let apply: CIColorKernel
    }

    static let compiled: Compiled = {
        func kernel(_ name: String, _ body: String) -> CIColorKernel {
            do {
                let kernels = try CIKernel.kernels(withMetalString: Kernels.helpers + shared + body)
                guard let kernel = kernels.first(where: { $0.name == name }) as? CIColorKernel else { fatalError("Missing kernel \(name)") }
                return kernel
            } catch {
                fatalError("Kernel \(name) failed to compile: \(error)")
            }
        }
        // Each from its own source string; see `Kernels.compile`.
        return Compiled(
            darkest: kernel("dehazeDarkestKernel", darkestSource),
            airlightWeight: kernel("dehazeAirlightWeightKernel", airlightWeightSource),
            normalizedDarkest: kernel("dehazeNormalizedDarkestKernel", normalizedDarkestSource),
            guideMoments: kernel("dehazeGuideMomentsKernel", guideMomentsSource),
            guideCoefficients: kernel("dehazeGuideCoefficientsKernel", guideCoefficientsSource),
            apply: kernel("dehazeKernel", applySource)
        )
    }()

    static let shared = #"""
    // ---- Dehaze ---------------------------------------------------------------
    // In linear Display P3, where the screen and saved files clip.

    // The airlight from its weighted average: never so dark that dividing by it explodes.
    float3 dehazeAirlight(float4 weighted) {
        return max(weighted.rgb / max(weighted.a, 1e-6), 0.05);
    }

    // Gamma-encoded brightness, the guided filter's guide.
    float dehazeGuide(float3 rgb) {
        return pow(clamp(dot(rgb, kLuma), 0.0, 1.5), 1.0 / 2.2);
    }
    """#

    static let darkestSource = #"""
    extern "C" [[stitchable]] float4 dehazeDarkestKernel(coreimage::sample_t s) {
        float3 p = max(kToP3 * s.rgb, 0.0);
        return float4(float3(min3(p.r, p.g, p.b)), 1.0);
    }
    """#

    // The color where the dark channel is within 15% of its brightest, weighted.
    static let airlightWeightSource = #"""
    extern "C" [[stitchable]] float4 dehazeAirlightWeightKernel(coreimage::sample_t s, coreimage::sample_t dark, coreimage::sample_t brightest) {
        float top = max(brightest.r, 1e-4);
        float w = smoothstep(0.85 * top, top, dark.r) + 1e-6;
        return float4(max(kToP3 * s.rgb, 0.0) * w, w);
    }
    """#

    static let normalizedDarkestSource = #"""
    extern "C" [[stitchable]] float4 dehazeNormalizedDarkestKernel(coreimage::sample_t s, coreimage::sample_t airlight) {
        float3 q = max(kToP3 * s.rgb, 0.0) / dehazeAirlight(airlight);
        return float4(float3(clamp(min3(q.r, q.g, q.b), 0.0, 1.0)), 1.0);
    }
    """#

    // (guide, haze, guide², guide · haze), to box-average.
    static let guideMomentsSource = #"""
    extern "C" [[stitchable]] float4 dehazeGuideMomentsKernel(coreimage::sample_t s, coreimage::sample_t haze) {
        float g = dehazeGuide(s.rgb);
        return float4(g, haze.r, g * g, g * haze.r);
    }
    """#

    // Per window, the line haze = a · guide + b that fits best; averaged again after.
    static let guideCoefficientsSource = #"""
    extern "C" [[stitchable]] float4 dehazeGuideCoefficientsKernel(coreimage::sample_t m, float epsilon) {
        float variance = max(m.b - m.r * m.r, 0.0);
        float covariance = m.a - m.r * m.g;
        float a = covariance / (variance + epsilon);
        return float4(a, m.g - a * m.r, 0.0, 1.0);
    }
    """#

    static let applySource = #"""
    extern "C" [[stitchable]] float4 dehazeKernel(coreimage::sample_t s, coreimage::sample_t ab, coreimage::sample_t weighted, float amount) {
        // Clear stays clear: Core Image can run this outside the photo (see PreviewRenderer.frame).
        if (s.a <= 0.0) { return s; }
        float3 airlight = dehazeAirlight(weighted);
        float haze = clamp(ab.r * dehazeGuide(s.rgb) + ab.g, 0.0, 1.0);
        float3 p = kToP3 * s.rgb;
        if (amount > 0.0) {
            float t = 1.0 - amount * 0.95 * haze;
            // Low enough to bring a channel below black is too low.
            float3 q = max(p, 0.0) / airlight;
            float lowest = 1.0 - min3(q.r, q.g, q.b);
            t = clamp(max(max(t, 0.1), lowest + 1e-3), 0.0, 1.0);
            p = (p - airlight) / t + airlight;
        } else {
            // Haze is bright: in a photo with nothing bright to measure, a veil of its color.
            float3 veil = airlight * max(1.0, 0.75 / max3(airlight.r, airlight.g, airlight.b));
            p = mix(p, veil, -amount * 0.55 * (0.4 + 0.6 * haze));
        }
        return float4(kFromP3 * p, s.a);
    }
    """#
}
