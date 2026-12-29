#!/usr/bin/env python3
"""Fits the built-in camera looks to what the cameras really produce.

    calibrate.py CAMERA photos      download the sample RAWs one by one, check our picture of each
                                    against the camera's JPEG, and keep small results of it
    calibrate.py CAMERA fit         fit every look, and score it on photos the fit didn't see
    calibrate.py CAMERA report      side-by-side pictures, and the presets as Swift
    calibrate.py CAMERA all         the three in order

CAMERA is a file in scripts/looks/cameras/. docs/LOOK-CALIBRATION.md explains the method and
how to add a camera. Run it through `just calibrate-looks`, which sets up Python.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import urllib.request
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path

import grade   # first: it keeps NumPy to one thread per process
import numpy as np
import rawpy

import chart
import color
import fuji
import rawbins
import report
import scenes
import sony

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CACHE = Path(os.environ.get("LOOKS_CACHE", Path.home() / "Library/Caches/LightEditor-looks"))
FIXTURES = Path(os.environ.get("EDITORCORE_RAW_FIXTURES", ROOT / "Fixtures"))
# References and renders are compared on this grid; a cell is averaged to one color.
LONG_EDGE, CELL = 480, 6
# Colors kept per photo: spread over what the photo has, and at random, as it looks.
SPREAD, AREA = 260, 500
# The chart counts as much as this many scenes.
CHART_WEIGHT = 2
# Each look is climbed from this many places on every THIN-th color, and from the best POLISH on all.
STARTS, THIN, POLISH = 12, 5, 3
# The scenes are held out in this many parts, each with its own fit from fewer starts.
FOLDS, FOLD_STARTS = 3, 4
# RAWs on disk at a time.
BATCH = 6
AGENT = "look-calibration/1.0"


class Camera:
    def __init__(self, name):
        self.name = name
        read = lambda name: json.loads((HERE / "cameras" / f"{name}.json").read_text())
        self.info = read(name)
        if "body" in self.info:
            # One brand's looks on another's photos: the photos and body of one, the looks of the other.
            looks = {key: value for key, value in read(self.info["looksFrom"]).items() if key in ("looks", "monochrome", "measurements", "extra")}
            self.other = Camera(self.info["looksFrom"])
            self.info = {**read(self.info["body"]), **looks, **self.info}
        self.work = ROOT / "build/looks" / name
        self.work.mkdir(parents=True, exist_ok=True)
        self.model = self.info["model"]
        self.looks = self.info["looks"]
        self.monochrome = set(self.info.get("monochrome", []))
        self.extension = self.info["extension"]

    def measurements(self):
        return self.cached(self.info["measurements"]) if "measurements" in self.info else None

    def cached(self, item):
        """A file that stays in the download cache."""
        path = CACHE / item["file"]
        if not path.exists():
            download(item["url"], path, item["sha256"])
        return path


def as_shot(model, path, look, measurements):
    """Our picture of a RAW exactly as it was shot, linear sRGB, to hold against its JPEG."""
    if model == "sony":
        return sony.render(path, look, as_shot=True)
    return fuji.render(look, measurements, fuji.sensor(path, measurements))


def patches(image, width, height):
    """The chart's patches in a picture of it, in the order their colors were given."""
    where = chart.cells()[np.argsort(chart.order())]
    return color.blocks(color.shrink(crop_to(image, width / height), width, height), CELL).reshape(-1, image.shape[-1])[where]


def from_light(template, path, sensor):
    """The matrix from light (XYZ) to what `sensor` reads, by the chart written into `template`."""
    chart.write(template, path)
    size = grid_size(rawbins.camera_jpeg(template).shape)
    return np.linalg.lstsq(chart.chart_light(), patches(sensor(path), *size), rcond=None)[0]


def exposed(colors, lightness, look):
    """Stops that give `colors` (XYZ) the median L* `lightness` in a look."""
    low, high = -6.0, 5.0
    for _ in range(16):
        stops = (low + high) / 2
        seen = np.median(color.lab(look((colors * 2**stops)[None])[0])[:, 0])
        low, high = (stops, high) if seen < min(max(lightness, 20), 70) else (low, stops)
    return stops


def sony_to_fuji(camera):
    """The matrix from `sony.sensor` to what `fuji.sensor` reads of the same scene.

    The cameras expose differently: for a picture as bright, one fills more of its sensor than
    the other. So the matrix also holds the usual difference between a scene exposed for ST
    and for Provia, each camera's standard look."""
    kept = camera.work / "across.npy"
    if not kept.exists():
        own, other, measurements = camera.cached(camera.info["template"]), camera.other.cached(camera.other.info["template"]), camera.measurements()
        to_sony = from_light(own, camera.work / "across.arw", sony.sensor)
        to_fuji = from_light(other, camera.work / "across.raf", lambda path: fuji.sensor(path, measurements, lens=False))
        for extension in ("arw", "raf"):
            (camera.work / f"across.{extension}").unlink()
        apart = [exposed(sample, lightness, lambda light: fuji.render("Provia", measurements, light @ to_fuji))
                 - exposed(sample, lightness, lambda light: sony.render(own, "ST", light=light @ to_sony)) for _, sample, lightness in scenes.load()]
        print(f"  the same picture takes {np.median(apart):+.2f} EV on the other camera's sensor ({np.percentile(apart, 10):+.2f} to {np.percentile(apart, 90):+.2f})")
        np.save(kept, np.linalg.inv(to_sony) @ to_fuji * 2 ** np.median(apart))
    return np.load(kept)


def grid_size(shape):
    height, width = shape[:2]
    scale = LONG_EDGE / max(width, height)
    return round(width * scale / CELL) * CELL, round(height * scale / CELL) * CELL


def crop_to(image, aspect):
    height, width = image.shape[:2]
    if width / height > aspect:
        n = round(height * aspect)
        return image[:, (width - n) // 2:(width - n) // 2 + n]
    n = round(width / aspect)
    return image[(height - n) // 2:(height - n) // 2 + n]


def download(url, path, sha256):
    path.parent.mkdir(parents=True, exist_ok=True)
    digest, part = hashlib.sha256(), path.with_suffix(".part")
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": AGENT}), timeout=120) as response, open(part, "wb") as file:
        while block := response.read(1 << 20):
            file.write(block)
            digest.update(block)
    if digest.hexdigest() != sha256:
        part.unlink()
        raise ValueError(f"{url} has the hash {digest.hexdigest()}, not {sha256}")
    part.rename(path)


# --- the app ---

def swift(camera, job):
    """Runs one step of LookCalibrationTests: the app's own decoder and render graph."""
    (camera.work / "job.json").write_text(json.dumps(job))
    command = ["--package-path", str(ROOT / "Packages/EditorCore")]
    subprocess.run(["swift", "build", "--build-tests", *command], check=True, stdout=subprocess.DEVNULL)
    result = subprocess.run(["swift", "test", "--skip-build", *command, "--filter", "LookCalibrationTests"],
                            env={**os.environ, "LOOK_CALIBRATION": str(camera.work)}, capture_output=True, text=True)
    if result.returncode:
        sys.exit(result.stdout[-4000:] + result.stderr[-4000:])


def floats(path, shape):
    return np.fromfile(path, np.float32).reshape(*shape, 4)[..., :3]


def render_colors(camera, colors, presets):
    """Loose colors (linear sRGB) through the app with each preset, unclipped."""
    width = 256
    height = -(-len(colors) // width)
    padded = np.zeros((height * width, 4), "<f4")
    padded[:len(colors), :3], padded[:, 3] = colors, 1
    padded.tofile(camera.work / "colors.base")
    names = [f"variant{i}" for i in range(len(presets))]
    for name, params in zip(names, presets):
        # Grain and clarity work on a picture, not on loose colors.
        alone = {k: v for k, v in params.items() if "grain" not in k and k != "light.clarity"}
        (camera.work / f"{name}.json").write_text(json.dumps(alone))
    swift(camera, {"step": "render", "pictures": [{"name": "colors", "width": width, "height": height}],
                   "variants": [{"name": name, "params": f"{name}.json"} for name in names]})
    rendered = [floats(camera.work / f"colors~{name}.out", (height * width,))[:len(colors)].astype(float) for name in names]
    for name in names:
        (camera.work / f"{name}.json").unlink()
        (camera.work / f"colors~{name}.out").unlink()
    return rendered


# --- photos ---

def _measure(job):
    """What one RAW's sensor data says: how close our picture of it is to the camera's JPEG,
    and the photo in every look on the grid."""
    model, path, sample, looks, measurements, across, width, height = job
    fitted = lambda image: color.shrink(crop_to(image, width / height), width, height)
    row, jpeg = None, fitted(rawbins.camera_jpeg(path))
    if sample.get("look") in looks and model != "jpeg":
        shot, made = color.blocks(jpeg, CELL), color.blocks(fitted(as_shot(model, path, sample["look"], measurements)), CELL)
        usable = shot.max(-1) < 0.97
        p, q = color.lab(shot)[usable], color.lab(made)[usable]
        error = color.delta_e(p, q)
        row = [error.mean(), np.median(error), np.percentile(error, 95), *(q - p).mean(0)]
    if not scored(sample):
        return row, None, None
    raw = rawbins.camera_rgb(path)[0]
    clipped = color.blocks(fitted((raw.max(-1, keepdims=True) > 0.9).astype(float)), CELL)[..., 0] > 0.01
    if model == "jpeg":
        pictures = [jpeg if look == sample["look"] else None for look in looks]
    elif model == "sony":
        light = fitted(sony.sensor(path))
        pictures = [sony.render(path, look, light=light) for look in looks]
    elif model == "fuji-on-sony":
        light = fitted(sony.sensor(path)) @ across
        pictures = [fuji.render(look, measurements, light) for look in looks]
    else:
        light = fitted(fuji.sensor(path, measurements, lens=False))
        pictures = [fuji.render(look, measurements, light) for look in looks]
    missing = np.full((height, width, 3), np.nan)
    return row, np.array([missing if p is None else p for p in pictures], np.float32), clipped


def scored(sample):
    return sample.get("use") != "validate"


def photos(camera):
    """Every sample RAW, a few at a time: they're large, and only small results are kept."""
    across = sony_to_fuji(camera) if camera.model == "fuji-on-sony" else None
    wanted = [s for s in camera.info["samples"] if not (camera.work / f"{s['name']}.photo.npz").exists()]
    for start in range(0, len(wanted), BATCH):
        batch, paths = [], {}

        def get(sample):
            if "fixture" in sample:
                return FIXTURES / sample["fixture"]
            path = CACHE / sample.get("file", f"{sample['name']}.{camera.extension}")
            if not path.exists() and "url" in sample:
                download(sample["url"], path, sample["sha256"])
            return path
        with ThreadPoolExecutor(3) as pool:
            for sample, path in zip(wanted[start:start + BATCH], pool.map(get, wanted[start:start + BATCH])):
                if path.exists():
                    batch.append(sample)
                    paths[sample["name"]] = path
                else:
                    print(f"  {sample['name']}: not on disk, skipped ({sample.get('source', path)})")
        if not batch:
            continue
        sizes = {s["name"]: grid_size(rawbins.camera_jpeg(paths[s["name"]]).shape) for s in batch}
        # Reference pictures are made from the sensor's own frame; JPEGs have lens corrections.
        swift(camera, {"step": "decode", "lensCorrection": camera.model == "jpeg", "raws": [
            {"name": s["name"], "path": str(paths[s["name"]]), "width": sizes[s["name"]][0], "height": sizes[s["name"]][1]} for s in batch if scored(s)]})
        jobs = [(camera.model, paths[s["name"]], s, camera.looks, camera.measurements(), across, *sizes[s["name"]]) for s in batch]
        with ProcessPoolExecutor(BATCH) as pool:
            for sample, (row, pictures, clipped) in zip(batch, pool.map(_measure, jobs)):
                keep(camera, sample, sizes[sample["name"]], row, pictures, clipped)
                if "url" in sample:
                    paths[sample["name"]].unlink()


def keep(camera, sample, size, row, pictures, clipped):
    name, kept = sample["name"], {}
    if row:
        kept["validation"] = row
        print(f"  {name:28} {sample['look']:21} ΔE00 to its JPEG: mean {row[0]:5.2f} median {row[1]:5.2f} p95 {row[2]:5.2f}"
              f"   ΔL {row[3]:+5.1f} Δa {row[4]:+5.1f} Δb {row[5]:+5.1f}  {sample.get('note', '')}")
    if pictures is not None:
        width, height = size
        base = floats(camera.work / f"{name}.base", (height, width))
        labs = np.array([color.lab(color.blocks(p, CELL)).reshape(-1, 3) for p in pictures])
        even = scenes.flat(color.srgb_encode(scenes.cells(base)))
        shown = labs[camera.looks.index(sample["look"]) if camera.model == "jpeg" else 0]
        usable = ~clipped.reshape(-1)
        spread = scenes.spread(shown, usable & even, SPREAD, 1)
        area = np.random.default_rng(1).permutation(np.flatnonzero(usable))[:AREA]
        flat_base = color.blocks(base, CELL).reshape(-1, 3)
        kept |= {"base": flat_base[spread], "targets": labs[:, spread], "area_base": flat_base[area], "area_targets": labs[:, area]}
        if sample.get("show"):
            kept |= {"pictures": pictures.astype(np.float16)}
        else:
            (camera.work / f"{name}.base").unlink()
    np.savez_compressed(camera.work / f"{name}.photo.npz", **kept)


# --- fit ---

def injected(camera):
    """The scenes of scenes.npz and the chart, seen by this camera: decoded colors, their
    CIELAB in every look, and which scene each is from (-1 is the chart and blown white)."""
    out = camera.work / "scenes.npz"
    if out.exists() and out.stat().st_mtime > scenes.FILE.stat().st_mtime:
        kept = np.load(out)
        return kept["base"], kept["targets"], kept["scenes"]
    template, measurements = camera.cached(camera.info["template"]), camera.measurements()
    count = chart.COLUMNS * chart.ROWS
    width, height = grid_size(rawbins.camera_jpeg(template).shape)
    across = sony_to_fuji(camera) if camera.model == "fuji-on-sony" else None

    def sensor(path):
        return fuji.sensor(path, measurements, lens=False) if camera.model == "fuji" else sony.sensor(path)

    def looked(look, light):
        if camera.model == "sony":
            return sony.render(template, look, light=light)
        return fuji.render(look, measurements, light if across is None else light @ across)

    # The chart's known light against what the sensor made of it: from light to sensor.
    to_sensor = from_light(template, camera.work / f"chart.{camera.extension}", sensor)
    with rawpy.imread(str(template)) as raw:
        reach = chart.camera_from_light(raw)
    light, scene = [], []
    for index, (colors, sample, lightness) in enumerate(scenes.load()):
        # Exposed so that this camera's picture is as bright as the photographer's.
        colors = np.clip(colors * 2 ** exposed(sample, lightness, lambda light: looked(camera.looks[0], light @ to_sensor)), 0, None)
        colors = colors[(colors @ reach).max(1) < 0.9]
        light.append(colors)
        scene += [index] * len(colors)
    light, scene = np.concatenate(light), np.array(scene)
    files = -(-len(light) // count)
    filled = np.resize(light, (files * count, 3))

    def reference(path):
        seen = sensor(path)
        return np.array([color.lab(patches(looked(look, seen), width, height)) for look in camera.looks])
    patch = chart.cells()[np.argsort(chart.order())]
    bases, targets = [], []
    for start in range(0, files + 1, BATCH):
        paths = []
        for i in range(start, min(start + BATCH, files + 1)):
            paths.append(camera.work / (f"chart.{camera.extension}" if i == files else f"scenes{i}.{camera.extension}"))
            if i < files:
                chart.write(template, paths[-1], filled[i * count:(i + 1) * count])
        swift(camera, {"step": "decode", "lensCorrection": False, "raws": [{"name": p.stem, "path": str(p), "width": width, "height": height} for p in paths]})
        with ThreadPoolExecutor(3) as pool:
            targets += list(pool.map(reference, paths))
        for path in paths:
            bases.append(color.blocks(floats(path.with_suffix(".base"), (height, width)), CELL).reshape(-1, 3)[patch])
            path.with_suffix(".base").unlink()
            path.unlink()
    used = np.r_[np.arange(len(light)), np.arange(files * count, (files + 1) * count)]
    base, targets = np.concatenate(bases)[used], np.concatenate(targets, 1)[:, used]
    scene = np.r_[scene, np.full(count, -1)]
    # Blown highlights, which the decoder gives as white and a little above: they must stay
    # as clean as the camera's, and no scene or chart color is that bright.
    blown = np.repeat([[1.0], [1.05], [1.25]], count // 3, 0) * np.ones(3)
    white = np.array([color.lab(looked(look, np.full((1, 1, 3), sony.FULL)))[0] for look in camera.looks])
    base, targets, scene = np.r_[base, blown], np.concatenate([targets, np.repeat(white, len(blown), 1)], 1), np.r_[scene, np.full(len(blown), -1)]
    np.savez(out, base=base, targets=targets, scenes=scene)
    return base, targets, scene


def measured(camera):
    """[(sample, results of `photos`)] for the photos scores are for."""
    found = []
    for sample in camera.info["samples"]:
        path = camera.work / f"{sample['name']}.photo.npz"
        if scored(sample) and path.exists():
            found.append((sample, np.load(path)))
    return found


def groups(camera, taken):
    """Which scene each photo shows: photos of one scene are held out together."""
    names = [s.get("scene", s["name"]) for s, _ in taken]
    return [sorted(set(names)).index(name) for name in names]


def _climb(job):
    """The fit of one look, without the scenes of `fold` if given: the preset, its mean error,
    and its errors on the scenes left out."""
    base, target, scene, monochrome, fold = job
    known = np.isfinite(target[:, 0])
    used = np.flatnonzero(known & (scene % FOLDS != fold) | known & (scene < 0) if fold is not None else known)

    def look(rows):
        weights = 1 / np.bincount(scene[rows] + 1)[scene[rows] + 1]
        weights[scene[rows] < 0] *= CHART_WEIGHT
        return grade.Fit(base[rows], target[rows], weights, monochrome)
    scout = look(used[::THIN])
    found = [scout.climb(scout.start(seed), rounds=30) for seed in range(STARTS if fold is None else FOLD_STARTS)]
    whole = look(used)
    best = sorted(found, key=lambda f: f[1])[:POLISH if fold is None else 1]
    params = whole.params(min((whole.climb(values) for values, _ in best), key=lambda f: f[1])[0])
    held, out = np.full(len(base), np.nan), known & (scene >= 0) & (scene % FOLDS == fold) if fold is not None else np.zeros(len(base), bool)
    if out.any():
        held[out] = grade.Fit(base[out], target[out], np.ones(out.sum()), monochrome).errors(params)
    return params, whole.errors(params).mean(), held


def fit(camera):
    taken = measured(camera)
    if camera.model == "jpeg":
        # Each photo shows one look, so the photos themselves are what there is to fit.
        base = np.concatenate([p["base"] for _, p in taken])
        targets = np.concatenate([p["targets"] for _, p in taken], 1)
        scene = np.repeat(groups(camera, taken), [len(p["base"]) for _, p in taken])
    else:
        base, targets, scene = injected(camera)
    print(f"  {len(base)} colors from {len(set(scene.tolist()) - {-1})} scenes")
    swift(camera, {"step": "current", "looks": camera.looks, "make": camera.info.get("body")})
    current = [json.loads((camera.work / f"{look}.current.json").read_text()) for look in camera.looks]
    folds = [f for f in range(FOLDS) if ((scene >= 0) & (scene % FOLDS == f)).any()]
    runs = [None] + (folds if len(folds) > 1 else [])
    fitted = []
    with ProcessPoolExecutor(max(os.cpu_count() - 2, 1)) as pool:
        climbs = [[pool.submit(_climb, (base, targets[i], scene, look in camera.monochrome, run)) for run in runs] for i, look in enumerate(camera.looks)]
        for (whole, *parts) in climbs:
            held = np.full(len(base), np.nan)
            for part in parts:
                errors = part.result()[2]
                held = np.where(np.isfinite(errors), errors, held)
            fitted.append((*whole.result()[:2], held))

    # From here on it's the app's own render that counts.
    colors = np.concatenate([base] + [p[key] for _, p in taken for key in ("base", "area_base")])
    rendered = render_colors(camera, colors, current + [f[0] for f in fitted] + [{}])
    splits = np.cumsum([len(base)] + [len(p[key]) for _, p in taken for key in ("base", "area_base")])[:-1]
    # Apple decodes Fujifilm's DR200 and DR400 photos far too dark, which no preset can make up for.
    aimed = np.array([s.get("camera") in camera.info.get("bodies", [s.get("camera")]) and "decodesDark" not in s for s, _ in taken])
    scores = {}
    for i, look in enumerate(camera.looks):
        params, promised, held = fitted[i]
        row = {"heldOut": per_scene(held, scene)}
        for kind, picture in (("none", rendered[-1]), ("current", rendered[i]), ("new", rendered[len(camera.looks) + i])):
            parts = np.split(color.lab(np.clip(picture, 0, 1)), splits)
            errors = color.delta_e(targets[i], parts[0])
            if kind == "new" and abs(np.nanmean(errors) - promised) > 0.05:
                sys.exit(f"{look}: the app renders the fitted preset at ΔE {np.nanmean(errors):.2f}, grade.py at {promised:.2f}. Did GradeGraph change?")
            row[kind] = per_scene(errors, scene)
            for key, at in (("targets", 1), ("area_targets", 2)):
                photo = [np.nanmean(color.delta_e(p[key][i], parts[at + 2 * n])) if np.isfinite(p[key][i]).any() else np.nan for n, (_, p) in enumerate(taken)]
                row[f"{kind}_{key}"] = photo
        scores[look] = row
        (camera.work / f"{look}.new.json").write_text(json.dumps(params))
        (camera.work / f"{look}.old.json").write_text(json.dumps(current[i]))
    (camera.work / "scores.json").write_text(json.dumps({"photos": [s["name"] for s, _ in taken], "aimed": aimed.tolist(), "looks": scores}, indent=1))
    print_scores(camera)


def per_scene(errors, scene):
    """Mean ΔE of the scenes, each counting once, without the chart."""
    known = np.isfinite(errors) & (scene >= 0)
    if not known.any():
        return None
    count = np.bincount(scene[known])
    return float((np.bincount(scene[known], errors[known])[count > 0] / count[count > 0]).mean())


def print_scores(camera):
    """Scenes: colors spread over what each scene has. Photos: real ones by the aimed-at
    bodies, which no fit saw; their spread colors, and all of the picture."""
    kept = json.loads((camera.work / "scores.json").read_text())
    aimed = np.array(kept["aimed"], bool)
    mean = lambda values, of: np.nanmean(np.array(values, float)[of]) if of.any() and np.isfinite(np.array(values, float)[of]).any() else np.nan
    print(f"  mean ΔE00 to the camera | {len(aimed)} photos, {aimed.sum()} by the bodies the looks are for")
    print(f"  {'':22} |      scenes: none current   new held out | photos: current  new | whole picture: current  new | other bodies: current  new")
    for look, row in kept["looks"].items():
        numbers = [mean(row[f"{kind}_{key}"], of) for key, of in (("targets", aimed), ("area_targets", aimed), ("area_targets", ~aimed)) for kind in ("current", "new")]
        print(f"  {look:22} | {row['none']:17.2f} {row['current']:7.2f} {row['new']:5.2f} {row['heldOut'] or np.nan:8.2f} | {numbers[0]:15.2f} {numbers[1]:4.2f} | {numbers[2]:22.2f} {numbers[3]:4.2f} | {numbers[4]:21.2f} {numbers[5]:4.2f}")


COMMANDS = {"photos": photos, "fit": fit, "report": lambda camera: report.write(camera, swift, floats)}

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("camera", choices=sorted(p.stem for p in (HERE / "cameras").glob("*.json")))
    parser.add_argument("command", choices=[*COMMANDS, "all"])
    arguments = parser.parse_args()
    camera = Camera(arguments.camera)
    for name in COMMANDS if arguments.command == "all" else [arguments.command]:
        print(name)
        COMMANDS[name](camera)
