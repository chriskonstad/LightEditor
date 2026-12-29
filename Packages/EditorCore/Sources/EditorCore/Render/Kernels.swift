import CoreImage
import os

/// Custom Core Image kernels, for the stages no built-in filter covers.
///
/// The kernels are Metal source compiled once at first use with
/// `CIKernel.kernels(withMetalString:)`. That keeps them inside this Swift package,
/// so `swift test` exercises the exact code the app ships, without a separate
/// metallib build step. All kernels take and return linear, extended-range RGB in
/// Core Image's working space (linear sRGB primaries).
public enum Kernels {
    struct Compiled: @unchecked Sendable {
        let headroom: CIColorKernel
        let tone: CIColorKernel
        let lumaCurve: CIColorKernel
        let hsl: CIColorKernel
        let grade: CIColorKernel
        let vignette: CIColorKernel
        let clipping: CIColorKernel
        let localContrast: CIColorKernel
        let vibrance: CIColorKernel
        let grain: CIColorKernel
        let softness: CIColorKernel
        let luminanceMask: CIColorKernel
        let colorMask: CIColorKernel
        let depthMask: CIColorKernel
        let maskOverlay: CIColorKernel
        let hslSelection: CIColorKernel
        let heal: CIColorKernel
    }

    static let compiled: Compiled = {
        let signpostID = Signposts.render.makeSignpostID()
        let state = Signposts.render.beginInterval("CompileKernels", id: signpostID)
        defer { Signposts.render.endInterval("CompileKernels", state) }
        return Compiled(
            headroom: compile("headroomKernel", headroomSource),
            tone: compile("toneKernel", toneSource),
            lumaCurve: compile("lumaCurveKernel", lumaCurveSource),
            hsl: compile("hslKernel", hslSource),
            grade: compile("gradeKernel", gradeSource),
            vignette: compile("vignetteKernel", vignetteSource),
            clipping: compile("clippingKernel", clippingSource),
            localContrast: compile("localContrastKernel", localContrastSource),
            vibrance: compile("vibranceKernel", vibranceSource),
            grain: compile("grainKernel", grainSource),
            softness: compile("softnessKernel", softnessSource),
            luminanceMask: compile("luminanceMaskKernel", luminanceMaskSource),
            colorMask: compile("colorMaskKernel", colorMaskSource),
            depthMask: compile("depthMaskKernel", depthMaskSource),
            maskOverlay: compile("maskOverlayKernel", maskOverlaySource),
            hslSelection: compile("hslSelectionKernel", hslSelectionSource),
            heal: compile("healKernel", healSource)
        )
    }()

    /// Each kernel is compiled from its own source string. Core Image mixes up the
    /// render pipelines of kernels that come from one shared Metal source when they
    /// render in the same context (seen on macOS and iOS 27), so never batch them.
    private static func compile(_ name: String, _ body: String) -> CIColorKernel {
        do {
            let kernels = try CIKernel.kernels(withMetalString: helpers + body)
            guard let kernel = kernels.first(where: { $0.name == name }) as? CIColorKernel else {
                fatalError("Missing kernel \(name)")
            }
            return kernel
        } catch {
            fatalError("Kernel \(name) failed to compile: \(error)")
        }
    }

    /// Compiles the kernels ahead of first use, off the main thread: the grade graph is
    /// built on the main thread, and compiling there would stall the first slider move.
    public static func warmUp() {
        _ = compiled
        _ = Dehaze.compiled
        _ = Glow.compiled
    }

    static let helpers = #"""
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // ---- Shared color helpers -------------------------------------------------

    constant float3 kLuma = float3(0.2126, 0.7152, 0.0722);

    // Linear sRGB to linear Display P3, to tell whether a color still fits P3, which
    // is what the screen and saved files hold.
    constant float3x3 kToP3 = float3x3(
        float3(0.8224621, 0.0331941, 0.0170827),
        float3(0.1775380, 0.9668058, 0.0723974),
        float3(0.0,       0.0,       0.9105199));
    constant float3x3 kFromP3 = float3x3(
        float3( 1.2249400, -0.0420568, -0.0196377),
        float3(-0.2249401,  1.0420569, -0.0786360),
        float3( 0.0,        0.0,        1.0982736));

    // Oklab from linear sRGB (Björn Ottosson, public domain).
    float3 linearToOklab(float3 c) {
        float l = 0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b;
        float m = 0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b;
        float s = 0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b;
        l = sign(l) * pow(abs(l), 1.0 / 3.0);
        m = sign(m) * pow(abs(m), 1.0 / 3.0);
        s = sign(s) * pow(abs(s), 1.0 / 3.0);
        return float3(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
    }

    float3 oklabToLinear(float3 lab) {
        float l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
        float m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
        float s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
        l = l * l * l; m = m * m * m; s = s * s * s;
        return float3(
             4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    }

    float bump(float lo, float peak, float hi, float x) {
        return smoothstep(lo, peak, x) * (1.0 - smoothstep(peak, hi, x));
    }
    """#

    // ---- Highlight headroom ---------------------------------------------------
    // The plain RAW decode's highlight roll-off, per channel in linear Display P3, on an
    // extended-range decode (see HighlightHeadroom): what the plain decode clips stays
    // past white.
    static let headroomSource = #"""
    \#(HighlightHeadroom.kernelTables)

    float headroomShoulder(float x) {
        if (x <= kShoulderStart) { return x; }
        float p = (x - kShoulderStart) / kShoulderStep;
        const int last = \#(HighlightHeadroom.values.count - 1);
        if (p >= float(last)) { return kShoulderValue[last] + kShoulderEndSlope * (x - kShoulderStart - kShoulderStep * float(last)); }
        int i = int(p);
        float t = p - float(i), t2 = t * t, t3 = t2 * t;
        return (2.0 * t3 - 3.0 * t2 + 1.0) * kShoulderValue[i] + (t3 - 2.0 * t2 + t) * kShoulderStep * kShoulderTangent[i]
             + (3.0 * t2 - 2.0 * t3) * kShoulderValue[i + 1] + (t3 - t2) * kShoulderStep * kShoulderTangent[i + 1];
    }

    extern "C" [[stitchable]] float4 headroomKernel(coreimage::sample_t s) {
        float3 p = kToP3 * s.rgb;
        p = float3(headroomShoulder(p.r), headroomShoulder(p.g), headroomShoulder(p.b));
        return float4(kFromP3 * p, s.a);
    }
    """#

    static let toneSource = #"""
    // ---- Tone -----------------------------------------------------------------
    // Exposure, then contrast / highlights / shadows / whites / blacks as a global
    // tone operator on luminance in a perceptual (gamma 2.2) domain, applied in turn.
    // Each step on its own keeps brighter tones brighter at any amount, so together
    // they never reverse tones either. RGB is scaled by the luminance ratio so hue is
    // preserved. light = (contrast, highlights, shadows, whites),
    // ends = (blacks, exposureGain, 0, 0); all amounts in -1...1.

    // Past white, a smooth ramp: 0 until 0.9, then growing to slope 1 from 1.1 on.
    float toneOverWhite(float v) {
        if (v <= 0.9) { return 0.0; }
        if (v >= 1.1) { return v - 1.0; }
        float d = v - 0.9;
        return d * d / 0.4;
    }

    float toneMap(float v, float4 light, float blacks) {
        const float pivot = 0.46;
        float x = clamp(v, 0.0, 1.0);
        v += light.x * 0.9 * (x - pivot) * x * (1.0 - x) * 2.0;
        // Highlights. Darkening holds from the band's peak up to white, by the amount
        // there and by its square at white itself, so a little keeps white white and
        // -100 takes it down as far as the peak; past white, a soft shoulder brings in
        // what the RAW holds above it. Brightening lifts the band and eases into white,
        // which stays white.
        x = clamp(v, 0.0, 1.0);
        if (light.y < 0.0) {
            float a = -light.y;
            v -= 0.22 * smoothstep(0.35, 0.75, v) * (a - (a - a * a) * smoothstep(0.75, 1.0, v)) + 0.6 * a * toneOverWhite(v);
        } else {
            v += light.y * 0.87 * smoothstep(0.4, 0.8, x) * (1.0 - x);
        }
        // Shadows. Darkening is a ratio, at most about 3 stops, so deep shadows never
        // pass below lighter ones; it matches the old offset for small amounts.
        x = clamp(v, 0.0, 1.0);
        float shadowBand = bump(0.0, 0.25, 0.65, x);
        if (light.z < 0.0) {
            v *= exp(light.z * 0.22 * shadowBand / max(v, 1e-4));
        } else {
            v += light.z * 0.22 * shadowBand;
        }
        x = clamp(v, 0.0, 1.0);
        v += light.w * 0.15 * smoothstep(0.55, 1.0, x);
        x = clamp(v, 0.0, 1.0);
        v += blacks * 0.12 * (1.0 - smoothstep(0.0, 0.3, x));
        return v;
    }

    extern "C" [[stitchable]] float4 toneKernel(coreimage::sample_t s, float4 light, float4 ends) {
        // Clear stays clear: Core Image can run this outside the photo (see PreviewRenderer.frame).
        if (s.a <= 0.0) { return s; }
        float3 rgb = s.rgb * ends.y;
        float y = max(dot(rgb, kLuma), 0.0);
        // Black has no color to scale; it lifts with the tones beside it, as gray.
        if (y < 1e-6) { return float4(float3(pow(max(toneMap(0.0, light, ends.x), 0.0), 2.2)), s.a); }
        float v = pow(y, 1.0 / 2.2);
        float v2 = max(toneMap(v, light, ends.x), 0.0);
        float y2 = pow(v2, 2.2);
        float gain = y2 / y;
        // Lifting near-black multiplies its color noise along with it; past 4x (two
        // stops) the extra light comes in neutral instead, as in the luma curve.
        return float4(y2 + (rgb - y) * min(gain, 4.0), s.a);
    }
    """#

    static let lumaCurveSource = #"""
    // ---- Luma curve -----------------------------------------------------------
    // Gives each pixel the brightness the curve asks for and keeps its hue and
    // saturation, by scaling RGB in linear light. `curved` is the pixel's luminance
    // (0...1) after the curve.

    extern "C" [[stitchable]] float4 lumaCurveKernel(coreimage::sample_t s, coreimage::sample_t curved) {
        if (s.a <= 0.0) { return s; }
        float y = max(dot(s.rgb, kLuma), 0.0);
        // Past white, the curve's end sets the gain, so highlights keep their shape.
        float gain = curved.r / max(min(y, 1.0), 1e-5);
        float target = y > 1e-5 ? y * gain : curved.r;
        // Lifting near-black multiplies its color noise along with it; past 4x (two
        // stops) the extra light comes in neutral instead.
        float3 color = (s.rgb - y) * min(gain, 4.0);
        // A brightened color can leave P3. Clipping would shift its hue, so give up just
        // enough saturation to fit. Colors already past white keep the room they had.
        float peak = max3((kToP3 * color).r, (kToP3 * color).g, (kToP3 * color).b);
        float3 before = kToP3 * s.rgb;
        float room = max(max3(before.r, before.g, before.b), 1.0) - target;
        if (gain > 1.0 && peak > room) { color *= max(room, 0.0) / peak; }
        return float4(target + color, s.a);
    }
    """#

    static let hslSource = #"""
    // ---- HSL mixer ------------------------------------------------------------
    // Eight hue bands in OkLCh. Each pixel's hue gives partition-of-unity weights
    // over its two neighboring bands, so adjustments blend smoothly with no banding.
    // Neutral pixels are left alone because every effect scales with chroma.

    constant float kBandHue[9] = { \#(HueBand.kernelCenters) };  // radians, wraps

    float bandParam(int i, float4 lo, float4 hi) {
        int j = i % 8;
        return j < 4 ? lo[j] : hi[j - 4];
    }

    extern "C" [[stitchable]] float4 hslKernel(coreimage::sample_t s, float4 hueLo, float4 hueHi, float4 satLo, float4 satHi, float4 lumLo, float4 lumHi) {
        float3 lab = linearToOklab(s.rgb);
        float chroma = length(lab.yz);
        if (chroma < 1e-5) { return s; }
        float h = atan2(lab.z, lab.y);
        if (h < kBandHue[0]) { h += 6.2831853; }

        int i = 0;
        for (int k = 0; k < 8; k++) { if (h >= kBandHue[k]) { i = k; } }
        float t = smoothstep(0.0, 1.0, (h - kBandHue[i]) / (kBandHue[i + 1] - kBandHue[i]));
        float hueShift = mix(bandParam(i, hueLo, hueHi), bandParam(i + 1, hueLo, hueHi), t);
        float satShift = mix(bandParam(i, satLo, satHi), bandParam(i + 1, satLo, satHi), t);
        float lumShift = mix(bandParam(i, lumLo, lumHi), bandParam(i + 1, lumLo, lumHi), t);

        // Each control fades in with chroma (HueBand.chromaGate). One gate as wide as
        // 0.06 for all three left 42% of a photo in no band.
        float hueGate = smoothstep(\#(HueBand.chromaGate(.hue).lowerBound), \#(HueBand.chromaGate(.hue).upperBound), chroma);
        float satGate = satShift < 0.0 ? 1.0 : hueGate;
        float lumGate = smoothstep(\#(HueBand.chromaGate(.luminance).lowerBound), \#(HueBand.chromaGate(.luminance).upperBound), chroma);
        float newHue = h + hueShift * \#(HueBand.maxHueTurn) * hueGate;
        float newChroma = chroma * max(1.0 + satShift * satGate, 0.0);
        float newL = lab.x * (1.0 + lumShift * 0.35 * lumGate);
        float3 outLab = float3(newL, newChroma * cos(newHue), newChroma * sin(newHue));
        return float4(oklabToLinear(outLab), s.a);
    }
    """#

    static let vibranceSource = #"""
    // ---- Vibrance -------------------------------------------------------------
    // Saturation that minds what's already colorful, in OkLCh, keeping each color's
    // lightness and hue. Raising it adds most to muted colors and little to vivid ones
    // or to skin; lowering it takes muted colors toward gray first and leaves vivid ones
    // the most. Core Image's CIVibrance, used before, did the reverse when lowered and
    // moved colors toward their RGB average, so deep blue got twice as bright.
    // amount in -1...1.

    constant float kSkinHue = \#(Vibrance.skinHue);  // OkLCh hue of skin, radians

    float3 vibranceAt(float3 lab, float factor) {
        return oklabToLinear(float3(lab.x, lab.yz * factor));
    }

    extern "C" [[stitchable]] float4 vibranceKernel(coreimage::sample_t s, float amount) {
        float3 lab = linearToOklab(s.rgb);
        float chroma = length(lab.yz);
        if (chroma < 1e-5) { return s; }
        float vivid = clamp(chroma / \#(Vibrance.vividChroma), 0.0, 1.0);
        if (amount < 0.0) {
            return float4(vibranceAt(lab, 1.0 + amount * (0.9 - 0.6 * vivid)), s.a);
        }
        float d = abs(atan2(lab.z, lab.y) - kSkinHue);
        float skin = 1.0 - smoothstep(0.25, 0.6, min(d, 6.2831853 - d));
        float factor = 1.0 + amount * 1.8 * (1.0 - vivid) * (1.0 - vivid) * (1.0 - 0.75 * skin);
        // Stop where the color would leave P3 (or the room it had past it), which would
        // clip and shift its hue.
        float3 before = kToP3 * s.rgb;
        float low = min(min3(before.r, before.g, before.b), 0.0);
        float high = max(max3(before.r, before.g, before.b), 1.0);
        float3 p = kToP3 * vibranceAt(lab, factor);
        if (min3(p.r, p.g, p.b) < low || max3(p.r, p.g, p.b) > high) {
            float fits = 1.0, leaves = factor;
            for (int i = 0; i < 6; i++) {
                float mid = 0.5 * (fits + leaves);
                float3 q = kToP3 * vibranceAt(lab, mid);
                if (min3(q.r, q.g, q.b) < low || max3(q.r, q.g, q.b) > high) { leaves = mid; } else { fits = mid; }
            }
            factor = fits;
        }
        return float4(vibranceAt(lab, factor), s.a);
    }
    """#

    static let gradeSource = #"""
    // ---- Color grading wheels -------------------------------------------------
    // Split toning in Oklab. Each wheel adds an (a, b) offset and a lightness shift,
    // weighted by the pixel's lightness; the global wheel applies everywhere.
    // balance moves the split points; blending widens the overlap.

    extern "C" [[stitchable]] float4 gradeKernel(coreimage::sample_t s, float3 shadows, float3 midtones, float3 highlights, float3 global, float2 blendBalance) {
        float3 lab = linearToOklab(s.rgb);
        float L = clamp(lab.x, 0.0, 1.0);
        float width = 0.06 + 0.3 * blendBalance.x;
        float shift = -0.18 * blendBalance.y;
        float sPivot = 0.35 + shift;
        float hPivot = 0.72 + shift;
        float ws = 1.0 - smoothstep(sPivot - width, sPivot + width, L);
        float wh = smoothstep(hPivot - width, hPivot + width, L);
        float wm = clamp(1.0 - ws - wh, 0.0, 1.0);
        float3 offset = ws * shadows + wm * midtones + wh * highlights + global;
        lab.yz += offset.xy;
        lab.x += offset.z * (0.25 + 0.75 * L);
        return float4(oklabToLinear(lab), s.a);
    }
    """#

    static let vignetteSource = #"""
    // ---- Vignette -------------------------------------------------------------
    // geometry = (centerX, centerY, halfDiagonal, aspect), params = (amount, midpoint).

    extern "C" [[stitchable]] float4 vignetteKernel(coreimage::sample_t s, float4 geometry, float2 params, coreimage::destination dest) {
        // Clear stays clear: Core Image can run this outside the photo (see PreviewRenderer.frame).
        if (s.a <= 0.0) { return s; }
        float2 d = dest.coord() - geometry.xy;
        float r = length(d) / geometry.z;
        float inner = 0.15 + 0.6 * params.y;
        float w = smoothstep(inner, 1.05, r);
        float amount = params.x;
        float3 rgb = s.rgb;
        if (amount < 0.0) {
            rgb *= 1.0 + amount * w * 0.9;
        } else {
            rgb = rgb + amount * w * 0.6 * (1.0 - clamp(rgb, 0.0, 1.0));
        }
        return float4(rgb, s.a);
    }
    """#

    static let clippingSource = #"""
    // ---- Clipping overlay -----------------------------------------------------

    // Tested in Display P3, where the screen and saved files clip: a saturated color
    // past sRGB but inside P3 isn't clipped. Red where a channel reaches white; blue
    // where the pixel saves as black (under half a step of 8-bit P3).
    extern "C" [[stitchable]] float4 clippingKernel(coreimage::sample_t s) {
        // Clear stays clear: Core Image can run this outside the photo (see PreviewRenderer.frame).
        if (s.a <= 0.0) { return s; }
        float3 c = kToP3 * s.rgb;
        if (max(c.r, max(c.g, c.b)) >= 0.999) { return float4(1.0, 0.1, 0.1, s.a); }
        if (dot(max(s.rgb, 0.0), kLuma) <= 0.00015) { return float4(0.1, 0.35, 1.0, s.a); }
        return s;
    }
    """#

    // ---- Local contrast (clarity and texture) ---------------------------------
    // Boosts the difference between luminance and a blurred copy, in a perceptual
    // domain. params = (amount -1...1, midtone protection 0...1). Midtone
    // protection keeps clarity from crushing shadows or blowing highlights.
    static let localContrastSource = #"""
    extern "C" [[stitchable]] float4 localContrastKernel(coreimage::sample_t s, coreimage::sample_t blurred, float2 params) {
        float y = max(dot(s.rgb, kLuma), 0.0);
        if (y < 1e-6) { return s; }
        float v = pow(y, 1.0 / 2.2);
        float vb = pow(max(dot(blurred.rgb, kLuma), 0.0), 1.0 / 2.2);
        float x = clamp(v, 0.0, 1.0);
        float weight = mix(1.0, 4.0 * x * (1.0 - x), params.y);
        float v2 = max(v + params.x * (v - vb) * weight * 1.5, 0.0);
        return float4(s.rgb * (pow(v2, 2.2) / y), s.a);
    }
    """#

    // ---- Film grain -----------------------------------------------------------
    // fine and coarse are noise fields around 0.5, coarse 2.5 times the size of fine;
    // in each, g is the grain every color shares and r, a and b each color's own (one
    // per dye layer). Grain is strongest in the midtones, like film.
    // settings = (amount, roughness, color), each 0...1. Roughness mixes in the coarse
    // field, so the grain clumps; color mixes in each layer's own grain, most in the
    // shadows. At 0 and 0 this is the monochrome grain of every version before 1.0.19.
    // spread scales each field, for grain finer than a pixel (see GradeGraph.grainSpread).
    static let grainSource = #"""
    extern "C" [[stitchable]] float4 grainKernel(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t coarse, float3 settings, float2 spread) {
        // Clear stays clear: Core Image can run this outside the photo (see PreviewRenderer.frame).
        if (s.a <= 0.0) { return s; }
        float amount = settings.x, rough = settings.y, color = settings.z;
        float y = max(dot(s.rgb, kLuma), 0.0);
        float v = clamp(pow(y, 1.0 / 2.2), 0.0, 1.0);
        float weight = 0.35 + 2.6 * v * (1.0 - v);
        // Color grain shows most in the shadows of a scan, where the negative is thinnest.
        // Mixing two independent fields keeps the grain as strong: divide by the spread of the mix.
        float t = color * (1.0 - 0.6 * v);
        float3 n = mix(float3(fine.g), float3(fine.r, fine.a, fine.b), t) - 0.5;
        if (t > 0.0) { n /= length(float2(1.0 - t, t)); }
        n *= spread.x;
        if (rough > 0.0) {
            // Clumps: some grain twice and a half the size.
            float3 c = mix(float3(coarse.g), float3(coarse.r, coarse.a, coarse.b), t) - 0.5;
            if (t > 0.0) { c /= length(float2(1.0 - t, t)); }
            c *= spread.y;
            float k = 0.45 * rough;
            n = (n + k * c) / sqrt(1.0 + k * k);
            // Crisp grains: a steeper, clipped field has sharp-edged specks instead of soft
            // blobs. Dividing by the steepness keeps the grain about as strong.
            float steep = 1.0 + 2.2 * rough;
            n = clamp(n * steep, -0.3, 0.3) / mix(1.0, steep, 0.5);
        }
        n *= amount * 0.45 * weight;
        float3 v2 = max(pow(y, 1.0 / 2.2) + n, 0.0);
        if (y < 1e-6) { return float4(max(n, 0.0) * 0.1, s.a); }
        return float4(s.rgb * (pow(v2, 2.2) / y), s.a);
    }
    """#

    // ---- Softness -------------------------------------------------------------
    // Film's fine detail is softer than a digital sensor's, and its colors bleed a
    // little into each other: each dye layer blurs the light it records, the bottom one
    // most. fine is the photo blurred a little, wide blurred more; both are averages of
    // the photo alone, so they divide by their alpha at its edges. The brightness comes
    // from fine and the color (its ratio to brightness) from wide.
    static let softnessSource = #"""
    extern "C" [[stitchable]] float4 softnessKernel(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t wide) {
        if (s.a <= 0.0) { return s; }
        float3 f = fine.rgb / max(fine.a, 1e-4);
        float3 w = wide.rgb / max(wide.a, 1e-4);
        float yf = dot(f, kLuma), yw = dot(w, kLuma);
        // Too dark (or out of gamut) to have a color of its own: blur it plainly.
        if (yf < 1e-5 || yw < 1e-5) { return float4(f, s.a); }
        return float4(w * (yf / yw), s.a);
    }
    """#

    // ---- Mask selectors -------------------------------------------------------
    // Both return the selection as an opaque gray image (1 = selected).

    // range = (low, high, feather) on gamma-encoded luminance.
    static let luminanceMaskSource = #"""
    extern "C" [[stitchable]] float4 luminanceMaskKernel(coreimage::sample_t s, float3 range) {
        float v = pow(clamp(dot(max(s.rgb, 0.0), kLuma), 0.0, 1.0), 1.0 / 2.2);
        float f = max(range.z, 0.001);
        float w = smoothstep(range.x - f, range.x, v) * (1.0 - smoothstep(range.y, range.y + f, v));
        return float4(float3(w), 1.0);
    }
    """#

    // A distance map (0 near, 1 far) between range.x and range.y, softened by range.z.
    static let depthMaskSource = #"""
    extern "C" [[stitchable]] float4 depthMaskKernel(coreimage::sample_t s, float3 range) {
        float v = s.r;
        float f = max(range.z, 0.001);
        float w = smoothstep(range.x - f, range.x, v) * (1.0 - smoothstep(range.y, range.y + f, v));
        return float4(float3(w), 1.0);
    }
    """#

    // target = (L, a, b, range) in Oklab. Chroma differences count more than
    // lightness, so a sampled blue selects the sky in light and shade alike.
    static let colorMaskSource = #"""
    extern "C" [[stitchable]] float4 colorMaskKernel(coreimage::sample_t s, float4 target) {
        float3 lab = linearToOklab(max(s.rgb, 0.0));
        float3 d = lab - target.xyz;
        float distance = length(float3(d.x * 0.35, d.y, d.z));
        float range = max(target.w, 0.01) * 0.25;
        float w = 1.0 - smoothstep(range * 0.5, range, distance);
        return float4(float3(w), 1.0);
    }
    """#

    // Tints the selected area red for the mask overlay.
    static let maskOverlaySource = #"""
    extern "C" [[stitchable]] float4 maskOverlayKernel(coreimage::sample_t s, coreimage::sample_t mask) {
        float w = clamp(mask.r, 0.0, 1.0) * 0.55;
        return float4(mix(s.rgb, float3(1.0, 0.12, 0.1), w), s.a);
    }
    """#

    // ---- HSL band selection ---------------------------------------------------
    // Shows which pixels one HSL band affects, with the same weights as the mixer,
    // measured on the photo as the mixer sees it (`before`), so a band whose colors
    // it has already changed still shows where it acts. Where it does, the photo
    // shows with the later stages but not the mixer (`shown`); elsewhere it turns
    // gray at the same lightness, as other editors show a selected color range
    // (darkening made partly affected colors look unselected).
    static let hslSelectionSource = #"""
    constant float kSelectHue[9] = { \#(HueBand.kernelCenters) };

    // gate = the chroma range where the held control fades in (as in hslKernel).
    extern "C" [[stitchable]] float4 hslSelectionKernel(coreimage::sample_t before, coreimage::sample_t shown, float band, float2 gate) {
        float3 lab = linearToOklab(before.rgb);
        float chroma = length(lab.yz);
        float h = atan2(lab.z, lab.y);
        if (h < kSelectHue[0]) { h += 6.2831853; }
        int i = 0;
        for (int k = 0; k < 8; k++) { if (h >= kSelectHue[k]) { i = k; } }
        float t = smoothstep(0.0, 1.0, (h - kSelectHue[i]) / (kSelectHue[i + 1] - kSelectHue[i]));
        int b = int(band + 0.5);
        float w = 0.0;
        if (i == b) { w = 1.0 - t; }
        if ((i + 1) % 8 == b) { w += t; }
        w *= smoothstep(gate.x, gate.y, chroma);
        float lightness = max(linearToOklab(shown.rgb).x, 0.0);
        float gray = lightness * lightness * lightness;
        return float4(mix(float3(gray), shown.rgb, clamp(w, 0.0, 1.0)), shown.a);
    }
    """#

    // ---- Heal -----------------------------------------------------------------
    // Frequency-separation healing: the source's fine texture on the target's
    // low-frequency tone and color. The target's tone comes from a normalized blur
    // of the area around the spot (weighted sum / weights), so the blemish being
    // removed doesn't tint its own fill.
    static let healSource = #"""
    extern "C" [[stitchable]] float4 healKernel(coreimage::sample_t source, coreimage::sample_t sourceLow, coreimage::sample_t targetWeightedLow, coreimage::sample_t weightLow) {
        float3 targetLow = targetWeightedLow.rgb / max(weightLow.r, 1e-4);
        return float4(source.rgb - sourceLow.rgb + targetLow, 1.0);
    }
    """#
}

/// Vibrance's constants, shared by its kernel and `scripts/looks/grade.py`.
enum Vibrance {
    /// The OkLCh hue of skin (radians, about 52°): pale to dark skin lies within 20° of it.
    static let skinHue = 0.91
    /// OkLCh chroma that counts as fully vivid: about sRGB's red, green and blue.
    static let vividChroma = 0.25
}
