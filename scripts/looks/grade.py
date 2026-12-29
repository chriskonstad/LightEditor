"""The editor's color controls in NumPy, and the fit of a preset to a camera's colors.

Fitting needs the slope of every color along every slider, thousands of times. Asking the
app's GPU graph for them is slow and its 16-bit floats blur small slopes, which leaves the
fit stuck. So this repeats the arithmetic of `GradeGraph`, `ToneCurves` and `Kernels.swift`
for loose colors. It never has the last word: `calibrate.py` renders every fitted preset
with the app itself, scores that, and stops if the two disagree.
"""
import os

# One look per process is faster than many threads sharing one look.
for variable in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ.setdefault(variable, "1")

from dataclasses import dataclass

import numpy as np

import color

BANDS = ("red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta")
RANGES = ("shadows", "midtones", "highlights")
LIGHT = ("exposure", "contrast", "highlights", "shadows", "whites", "blacks")
# Where the tone curves have points: closer together at both ends, where looks bend most.
CURVE = (0, 0.1, 0.2, 0.35, 0.5, 0.65, 0.8, 0.9, 1)
MAIN, RED, GREEN, BLUE, LUMA = "light.toneCurve", "light.toneCurve.red", "light.toneCurve.green", "light.toneCurve.blue", "light.toneCurve.luma"

_LUMINANCE = np.array([0.2126, 0.7152, 0.0722])
_BAND_HUES = np.array([0.51, 0.96, 1.92, 2.49, 3.40, 4.61, 5.06, 5.73, 6.79])
_TO_P3 = np.array([[0.8224621, 0.1775380, 0], [0.0331941, 0.9668058, 0], [0.0170827, 0.0723974, 0.9105199]]).T
_FROM_P3 = np.linalg.inv(_TO_P3)
_TO_LMS = np.array([[0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566], [0.0883024619, 0.2817188376, 0.6299787005]]).T
_TO_LAB = np.array([[0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099], [0.0259040371, 0.7827717662, -0.8086757660]]).T
_FROM_LAB = np.array([[1, 0.3963377774, 0.2158037573], [1, -0.1055613458, -0.0638541728], [1, -0.0894841775, -1.2914855480]]).T
_FROM_LMS = np.array([[4.0767416621, -3.3077115913, 0.2309699292], [-1.2684380046, 2.6097574011, -0.3413193965], [-0.0041960863, -0.7034186147, 1.7076147010]]).T
_STEPS = np.linspace(0, 1, 1024)


def _oklab(linear):
    return np.cbrt(linear @ _TO_LMS) @ _TO_LAB


def _smoothstep(low, high, x):
    t = np.clip((x - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)


def _bump(low, peak, high, x):
    return _smoothstep(low, peak, x) * (1 - _smoothstep(peak, high, x))


def _curve_table(heights):
    """`ToneCurveSampler`: monotone cubic interpolation through the points."""
    x, y = np.array(CURVE, float), np.clip(heights, 0, 1)
    width = np.diff(x)
    slope = np.diff(y) / width
    tangent = np.concatenate([slope[:1], np.where(slope[:-1] * slope[1:] <= 0, 0, (slope[:-1] + slope[1:]) / 2), slope[-1:]])
    for i in np.flatnonzero(slope == 0):
        tangent[i] = tangent[i + 1] = 0
    for i in np.flatnonzero(slope):
        a, b = tangent[i] / slope[i], tangent[i + 1] / slope[i]
        if a * a + b * b > 9:
            limit = 3 / np.hypot(a, b)
            tangent[i], tangent[i + 1] = limit * a * slope[i], limit * b * slope[i]
    i = np.clip(np.searchsorted(x, _STEPS) - 1, 0, len(slope) - 1)
    t = (_STEPS - x[i]) / width[i]
    return np.clip((2 * t**3 - 3 * t**2 + 1) * y[i] + (t**3 - 2 * t**2 + t) * width[i] * tangent[i]
                   + (3 * t**2 - 2 * t**3) * y[i + 1] + (t**3 - t**2) * width[i] * tangent[i + 1], 0, 1)


def _wheel_direction(x, y):
    """`ColorMath.wheelPolar` and `oklabDirection`: a wheel point as an (a, b) offset."""
    strength = min(np.hypot(x, y), 1)
    if strength == 0:
        return np.zeros(2)
    hue = np.degrees(np.arctan2(y, x)) % 360 / 60
    up = 1 - abs(hue % 2 - 1)
    rgb = [(1, up, 0), (up, 1, 0), (0, 1, up), (0, up, 1), (up, 0, 1), (1, 0, up)][min(int(hue), 5)]
    ab = _oklab(color.srgb_decode(np.array(rgb, float)))[1:]
    return ab / np.hypot(*ab) * strength * 0.09


# `Vibrance` in Kernels.swift: OkLCh hue of skin, and the chroma counted as fully vivid.
_SKIN_HUE, _VIVID = 0.91, 0.25


def _from_oklab(lab):
    return ((lab @ _FROM_LAB) ** 3) @ _FROM_LMS


def _vibrance(rgb, amount):
    """`vibranceKernel`: scales OkLCh chroma by how muted a color is, keeping L and hue.
    `amount` in -1...1."""
    lab = _oklab(rgb)
    chroma = np.hypot(lab[:, 1], lab[:, 2])
    vivid = np.clip(chroma / _VIVID, 0, 1)
    if amount < 0:
        factor = 1 + amount * (0.9 - 0.6 * vivid)
    else:
        d = np.abs(np.arctan2(lab[:, 2], lab[:, 1]) - _SKIN_HUE)
        skin = 1 - _smoothstep(0.25, 0.6, np.minimum(d, 2 * np.pi - d))
        factor = 1 + amount * 1.8 * (1 - vivid) ** 2 * (1 - 0.75 * skin)
        # Stop where the color would leave P3, or the room it had past it.
        before = rgb @ _TO_P3
        low, high = np.minimum(before.min(1), 0), np.maximum(before.max(1), 1)

        def leaves(f, rows):
            p = _from_oklab(np.stack([lab[rows, 0], lab[rows, 1] * f, lab[rows, 2] * f], 1)) @ _TO_P3
            return (p.min(1) < low[rows]) | (p.max(1) > high[rows])
        out = np.flatnonzero(leaves(factor, slice(None)))
        if out.size:
            fits, past = np.ones(out.size), factor[out]
            for _ in range(6):
                mid = 0.5 * (fits + past)
                gone = leaves(mid, out)
                past, fits = np.where(gone, mid, past), np.where(gone, fits, mid)
            factor = factor.copy()
            factor[out] = fits
    moved = _from_oklab(np.stack([lab[:, 0], lab[:, 1] * factor, lab[:, 2] * factor], 1))
    return np.where((chroma < 1e-5)[:, None], rgb, moved)


def _over_white(v):
    """`toneOverWhite`: 0 until 0.9, then growing to slope 1 from 1.1 on."""
    return np.where(v <= 0.9, 0, np.where(v >= 1.1, v - 1, (v - 0.9) ** 2 / 0.4))


def tone_map(v, contrast, highlights, shadows, whites, blacks):
    """`toneMap` in Kernels.swift, on gamma-2.2 luminance; amounts in -1...1, applied in turn."""
    x = np.clip(v, 0, 1)
    v = v + contrast * 0.9 * (x - 0.46) * x * (1 - x) * 2
    x = np.clip(v, 0, 1)
    if highlights < 0:
        a = -highlights
        v = v - 0.22 * _smoothstep(0.35, 0.75, v) * (a - (a - a * a) * _smoothstep(0.75, 1, v)) - 0.6 * a * _over_white(v)
    else:
        v = v + highlights * 0.87 * _smoothstep(0.4, 0.8, x) * (1 - x)
    x = np.clip(v, 0, 1)
    band = _bump(0, 0.25, 0.65, x)
    v = v * np.exp(shadows * 0.22 * band / np.maximum(v, 1e-4)) if shadows < 0 else v + shadows * 0.22 * band
    x = np.clip(v, 0, 1)
    v = v + whites * 0.15 * _smoothstep(0.55, 1, x)
    x = np.clip(v, 0, 1)
    return v + blacks * 0.12 * (1 - _smoothstep(0, 0.3, x))


@dataclass
class Slider:
    """A control the fit moves. `cost` is what a full move must improve the match by, so
    sliders that hardly help stay at rest; `stage` is the first step it changes."""
    key: str
    low: float
    high: float
    cost: float
    stage: int
    rest: float = 0
    step: float = 1        # presets store multiples of this
    part: object = None    # which curve point, or which axis of a wheel


def sliders(monochrome):
    """Every control that changes colors on their own, whatever is next to them.

    At these costs hard colors match about 0.04 worse than they could, photos as well as they
    could, and few sliders pull against each other, so a preset's Amount fades it evenly.
    """
    def curve(key, reach, stage):
        return [Slider(key, max(x - reach, 0), min(x + reach, 1), 0.04, stage, x, 0.002, i) for i, x in enumerate(CURVE)]
    found = [Slider("light.exposure", -1.5, 1.5, 0.04, 0, step=0.01)]
    found += [Slider(f"light.{name}", -100, 100, 0.06, 0) for name in LIGHT[1:]]
    found += curve(MAIN, 0.25, 1)
    # In a monochrome look these run before the color goes, so they set how light each
    # color gets: a channel mixer.
    for key in (RED, GREEN, BLUE):
        found += curve(key, 0.3, 1)
    if not monochrome:
        found += curve(LUMA, 0.25, 2)
        found += [Slider("color.saturation", -100, 100, 0.06, 2), Slider("color.vibrance", -100, 100, 0.06, 2)]
        found += [Slider(f"color.hsl.{band}.{part}", -100, 100, 0.08, 3) for band in BANDS for part in ("hue", "saturation", "luminance")]
    for name in RANGES:
        found += [Slider(f"grade.{name}", -0.7, 0.7, 0.04, 4, step=0.002, part=axis) for axis in ("x", "y")]
        found.append(Slider(f"grade.{name}.lum", -100, 100, 0.06, 4))
    return found + [Slider("grade.blending", 0, 100, 0.04, 4, rest=50), Slider("grade.balance", -100, 100, 0.04, 4)]


class Fit:
    """Fits one look: `base` are decoded colors (linear sRGB), `target` the camera's CIELAB."""

    # Differences well below this (ΔE2000) aren't worth trading against larger ones.
    SOFTNESS = 0.3

    def __init__(self, base, target, weights, monochrome):
        self.base, self.target, self.weights = np.asarray(base, float), np.asarray(target, float), weights / weights.sum()
        self.monochrome = monochrome
        self.sliders = sliders(monochrome)
        self.at = {(s.key, s.part): i for i, s in enumerate(self.sliders)}
        self.low, self.high, self.rest = (np.array([getattr(s, name) for s in self.sliders], float) for name in ("low", "high", "rest"))
        self.stiffness = np.array([s.cost for s in self.sliders]) / np.maximum(self.high - self.rest, 1e-9) ** 2
        self.stiffness[self.high <= self.rest] = 0.04 / 0.25**2
        self.metric = self._metric()

    def _metric(self):
        """CIEDE2000 near each target as a matrix: |M · difference| is the ΔE."""
        h = 0.05
        step = np.eye(3) * h
        alone = [color.delta_e(self.target, self.target + step[i]) ** 2 for i in range(3)]
        square = np.empty((len(self.target), 3, 3))
        for i in range(3):
            square[:, i, i] = alone[i]
            for j in range(i):
                both = color.delta_e(self.target, self.target + step[i] + step[j]) ** 2
                square[:, i, j] = square[:, j, i] = (both - alone[i] - alone[j]) / 2
        values, vectors = np.linalg.eigh(square / h**2)
        return np.einsum("nij,nj,nkj->nik", vectors, np.sqrt(np.maximum(values, 1e-6)), vectors)

    def render(self, values, first=0, kept=None):
        """The colors with these slider values, as CIELAB, and each stage's result. Stages
        before `first` come from `kept`."""
        def get(key, part=None, rest=0):
            index = self.at.get((key, part))
            return rest if index is None else values[index]

        def table(key):
            return _curve_table([get(key, i) for i in range(len(CURVE))])
        stages = dict(kept or {})
        if first <= 0:   # toneKernel
            rgb = self.base * 2 ** get("light.exposure")
            contrast, highlights, shadows, whites, blacks = (get(f"light.{name}") / 100 for name in LIGHT[1:])
            y = np.maximum(rgb @ _LUMINANCE, 0)
            amounts = (contrast, highlights, shadows, whites, blacks)
            lifted = np.maximum(tone_map(np.maximum(y, 1e-6) ** (1 / 2.2), *amounts), 0) ** 2.2
            gain = lifted / np.maximum(y, 1e-6)
            rgb = lifted[:, None] + (rgb - y[:, None]) * np.minimum(gain, 4)[:, None]
            # Black has no color to scale; it lifts as gray.
            black = np.maximum(tone_map(np.zeros(1), *amounts), 0) ** 2.2
            rgb = np.where((y < 1e-6)[:, None], black[:, None], rgb)
            stages[0] = color.srgb_encode(rgb @ _TO_P3)
        if first <= 1:   # ToneCurves: RGB, then red, green and blue
            encoded = np.interp(stages[0], _STEPS, table(MAIN))
            stages[1] = color.srgb_decode(np.stack([np.interp(encoded[:, i], _STEPS, table(key)) for i, key in enumerate((RED, GREEN, BLUE))], 1)) @ _FROM_P3
        if first <= 2:   # luma curve, vibrance, saturation
            rgb = stages[1]
            if not self.monochrome:
                rgb = self._luma_curve(rgb, table(LUMA))
                if amount := get("color.vibrance"):
                    rgb = _vibrance(rgb, amount / 100)
            y = (rgb @ _LUMINANCE)[:, None]
            stages[2] = y + (rgb - y) * (0 if self.monochrome else 1 + get("color.saturation") / 100)
        if first <= 3:   # hslKernel
            lab = _oklab(stages[2])
            stages[3] = lab if self.monochrome else self._hsl(lab, get)
        lab = stages[3]   # gradeKernel
        light = np.clip(lab[:, 0], 0, 1)
        width, shift = 0.06 + 0.3 * get("grade.blending", rest=50) / 100, -0.18 * get("grade.balance") / 100
        dark = 1 - _smoothstep(0.35 + shift - width, 0.35 + shift + width, light)
        bright = _smoothstep(0.72 + shift - width, 0.72 + shift + width, light)
        offset = 0
        for name, share in zip(RANGES, (dark, np.clip(1 - dark - bright, 0, 1), bright)):
            a, b = _wheel_direction(get(f"grade.{name}", "x"), get(f"grade.{name}", "y"))
            offset = offset + share[:, None] * np.array([get(f"grade.{name}.lum") / 100 * 0.15, a, b])
        lab = lab + offset * np.stack([0.25 + 0.75 * light, np.ones_like(light), np.ones_like(light)], 1)
        return color.lab(np.clip((lab @ _FROM_LAB) ** 3 @ _FROM_LMS, 0, 1)), stages

    @staticmethod
    def _luma_curve(rgb, table):
        y = np.maximum(rgb @ _LUMINANCE, 0)
        curved = color.srgb_decode(np.interp(color.srgb_encode(y), _STEPS, table))
        gain = curved / np.maximum(np.minimum(y, 1), 1e-5)
        light = np.where(y > 1e-5, y * gain, curved)
        chroma = (rgb - y[:, None]) * np.minimum(gain, 4)[:, None]
        peak, room = (chroma @ _TO_P3).max(1), np.maximum((rgb @ _TO_P3).max(1), 1) - light
        fits = np.where((gain > 1) & (peak > room), np.maximum(room, 0) / np.maximum(peak, 1e-9), 1)
        return light[:, None] + chroma * fits[:, None]

    @staticmethod
    def _hsl(lab, get):
        chroma, hue = np.hypot(lab[:, 1], lab[:, 2]), np.arctan2(lab[:, 2], lab[:, 1])
        hue = np.where(hue < _BAND_HUES[0], hue + 2 * np.pi, hue)
        band = np.clip(np.searchsorted(_BAND_HUES, hue, "right") - 1, 0, 7)
        t = _smoothstep(0, 1, (hue - _BAND_HUES[band]) / (_BAND_HUES[band + 1] - _BAND_HUES[band]))

        def amount(part):
            of = np.array([get(f"color.hsl.{name}.{part}") / 100 for name in BANDS + BANDS[:1]])
            return of[band] * (1 - t) + of[band + 1] * t
        # `HueBand.chromaGate`: each control fades in with chroma; lowering saturation doesn't.
        hue_gate, light_gate = _smoothstep(0, 0.02, chroma), _smoothstep(0.005, 0.035, chroma)
        saturation = amount("saturation")
        hue = hue + amount("hue") * 0.5 * hue_gate
        chroma = chroma * np.maximum(1 + saturation * np.where(saturation < 0, 1, hue_gate), 0)
        return np.stack([lab[:, 0] * (1 + amount("luminance") * 0.35 * light_gate), chroma * np.cos(hue), chroma * np.sin(hue)], 1)

    def _difference(self, lab):
        return np.einsum("nij,nj->ni", self.metric, lab - self.target)

    def _objective(self, difference, values):
        """Mean ΔE (smooth near zero) plus what the sliders cost."""
        size = np.sqrt((difference**2).sum(1) + self.SOFTNESS**2) - self.SOFTNESS
        return (self.weights * size).sum() + 0.5 * (self.stiffness * (values - self.rest) ** 2).sum()

    def climb(self, values, rounds=80):
        """Levenberg-Marquardt from `values`: the best slider values nearby, and their objective."""
        lab, stages = self.render(values)
        difference = self._difference(lab)
        best, damping, count = self._objective(difference, values), 1e-2, len(values)
        for _ in range(rounds):
            slopes = np.empty((count, difference.size))
            for i, slider in enumerate(self.sliders):
                nudge = 1e-4 * (slider.high - slider.low)
                nudge = -nudge if values[i] + nudge > slider.high else nudge
                moved = values.copy()
                moved[i] += nudge
                slopes[i] = ((self._difference(self.render(moved, slider.stage, stages)[0]) - difference) / nudge).ravel()
            pull = slopes * np.repeat(self.weights / np.sqrt((difference**2).sum(1) + self.SOFTNESS**2), 3)
            normal = pull @ slopes.T + np.diag(self.stiffness)
            gradient = pull @ difference.ravel() + self.stiffness * (values - self.rest)
            before = best
            for _ in range(10):
                # Sliders pushed against their end stay there and leave the solve.
                free = ~((values <= self.low) & (gradient > 0) | (values >= self.high) & (gradient < 0))
                system = normal[np.ix_(free, free)]
                system = system + np.diag(np.diag(system) * damping + 1e-14)
                trial = values.copy()
                trial[free] -= np.linalg.solve(system, gradient[free])
                trial = np.clip(trial, self.low, self.high)
                lab, trial_stages = self.render(trial)
                trial_difference = self._difference(lab)
                score = self._objective(trial_difference, trial)
                if score < best:
                    values, difference, stages, best = trial, trial_difference, trial_stages, score
                    damping = max(damping / 4, 1e-7)
                    break
                damping *= 5
            if before - best < 1e-5:
                break
        return values, best

    def start(self, seed):
        """Where to climb from: every slider at rest, or, past seed 0, somewhere random."""
        jump = (np.random.default_rng(seed).random(len(self.rest)) - 0.5) * 0.35 * (self.high - self.low)
        return np.clip(self.rest + jump, self.low, self.high) if seed else self.rest.copy()

    def params(self, values):
        """The values as a preset stores them, rounded, without the ones left at rest."""
        params = {"color.saturation": -100} if self.monochrome else {}
        for slider, value in zip(self.sliders, values):
            value = round(round(value / slider.step) * slider.step, 4)
            if isinstance(slider.part, int):
                params.setdefault(slider.key, {"curve": []})["curve"].append([slider.rest, value])
            elif slider.part:
                params.setdefault(slider.key, {})[slider.part] = value
            elif value != slider.rest:
                params[slider.key] = value
        return params

    def values(self, params):
        """The slider values of a preset made by `params`."""
        values = self.rest.copy()
        for i, slider in enumerate(self.sliders):
            if slider.key in params:
                stored = params[slider.key]
                values[i] = stored["curve"][slider.part][1] if isinstance(slider.part, int) else stored[slider.part] if slider.part else stored
        return values

    def errors(self, params):
        """ΔE2000 per color."""
        return color.delta_e(self.target, self.render(self.values(params))[0])
