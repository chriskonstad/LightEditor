#!/usr/bin/env python3
"""Cloud inpainting trial: Gemini's hard-mask editing against the app's LaMa, on the repo's
own test photos (Fixtures/). Throwaway spike tool for docs/spikes/cloud-inpaint.md.

    python3 Spikes/CloudInpaint/trial.py                       # crops, masks and LaMa fills only
    python3 Spikes/CloudInpaint/trial.py --key-file <file>     # and Gemini (paid-tier key)

The key is read from the file you name and sent only to Google, in a header; it's never
written anywhere. Requests use store: false, so Google keeps them only for abuse checks.
Results go to build/cloud-inpaint/: per case the crop, the mask, each engine's raw fill and
composite, then sheet.jpg (crop | mask | LaMa | Gemini) and results.json.
"""
import argparse
import base64
import io
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps

Image.MAX_IMAGE_PIXELS = None
ROOT = Path(__file__).resolve().parents[2]
SEND = 2048  # Gemini's 2K square, about the crop size Remove would send
GEMINI_MODEL = "gemini-nano-banana-3"
GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta/interactions"

REMOVE = ("Remove everything inside the masked area and fill it with what would naturally be behind it, "
          "continuing the surrounding background seamlessly. Don't add any people, objects or text. "
          "Match the photo's lighting, perspective, focus, grain and sharpness.")
PLANT = ("Replace the sign inside the masked area with a terracotta pot holding a small leafy green shrub, "
         "standing on the sidewalk. Match the photo's lighting, perspective, focus, grain and sharpness.")

# Boxes are (left, top, right, bottom) on the photo scaled to a 1200 px long edge.
CASES = [
    ("railing", "DSC04319.ARW", (880, 244, 1200, 564), (985, 334, 1092, 474), REMOVE),
    ("sign", "DSC04319.ARW", (30, 232, 286, 488), (126, 320, 190, 400), REMOVE),
    ("sign-to-plant", "DSC04319.ARW", (30, 232, 286, 488), (126, 320, 190, 400), PLANT),
    ("runner-in-crowd", "DSC04319.ARW", (459, 202, 979, 722), (645, 248, 795, 678), REMOVE),
    ("runner-at-edge", "DSC04319.ARW", (0, 200, 560, 760), (0, 222, 130, 745), REMOVE),
    ("background-person", "DSC06383.ARW", (0, 310, 320, 630), (45, 368, 160, 572), REMOVE),
]


def render(raw: str, out: Path) -> Image.Image:
    """The RAW at full size, as macOS's own decoder renders it (sips)."""
    png = out / "renders" / (Path(raw).stem + ".png")
    if not png.exists():
        png.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["sips", "-s", "format", "png", str(ROOT / "Fixtures" / raw), "--out", str(png)],
                       check=True, capture_output=True)
    return ImageOps.exif_transpose(Image.open(png)).convert("RGB")


def scaled(box, scale):
    return tuple(round(v * scale) for v in box)


def prepare(case, out: Path, renders: dict):
    name, raw, crop_box, mask_box, prompt = case
    if raw not in renders:
        renders[raw] = render(raw, out)
    photo = renders[raw]
    scale = max(photo.size) / 1200
    crop_full = scaled(crop_box, scale)
    crop = photo.crop(crop_full)
    # The mask in crop coordinates at the send size: a rounded box, like a brushed blob.
    k = SEND / crop.width
    left, top, right, bottom = [(v - o) * scale * k for v, o in zip(mask_box, crop_box[:2] * 2)]
    mask = Image.new("L", (SEND, SEND), 0)
    ImageDraw.Draw(mask).rounded_rectangle((left, top, right, bottom), radius=0.2 * min(right - left, bottom - top), fill=255)
    sent = crop.resize((SEND, SEND), Image.LANCZOS)
    # What's uploaded: JPEG, as the app would send over hotel Wi-Fi; the mask must be PNG.
    buffer = io.BytesIO()
    sent.save(buffer, "JPEG", quality=95)
    jpeg = buffer.getvalue()
    sent = Image.open(io.BytesIO(jpeg)).convert("RGB")
    folder = out / name
    folder.mkdir(parents=True, exist_ok=True)
    crop.save(folder / "crop-full.png")
    sent.save(folder / "crop.png")
    mask.save(folder / "mask.png")
    (folder / "crop.jpg").write_bytes(jpeg)
    return {"name": name, "raw": raw, "prompt": prompt, "crop": crop, "sent": sent, "mask": mask, "jpeg": jpeg,
            "folder": folder, "crop_px": crop.width}


def feathered(mask: Image.Image, size) -> Image.Image:
    """The mask grown a little and softened, at `size`, for compositing a fill back."""
    m = mask.resize(size, Image.BILINEAR)
    grow = max(3, round(size[0] * 0.004)) | 1
    return m.filter(ImageFilter.MaxFilter(grow)).filter(ImageFilter.GaussianBlur(size[0] * 0.003))


def composite(fill: Image.Image, case) -> Image.Image:
    crop = case["crop"]
    return Image.composite(fill.convert("RGB").resize(crop.size, Image.LANCZOS), crop, feathered(case["mask"], crop.size))


def preservation(fill: Image.Image, case) -> dict:
    """How closely the fill kept the pixels outside the mask (0–255 per channel)."""
    sent, mask = case["sent"], case["mask"]
    returned = fill.convert("RGB")
    resized = returned.size != sent.size
    if resized:
        returned = returned.resize(sent.size, Image.LANCZOS)
    outside = ImageOps.invert(mask.filter(ImageFilter.MaxFilter(41)))
    diff = ImageChops.difference(returned, sent)
    bands = [list(b.getdata()) for b in diff.split()]
    keep = list(outside.getdata())
    total = count = within2 = 0
    for i, k in enumerate(keep):
        if k:
            d = (bands[0][i], bands[1][i], bands[2][i])
            total += sum(d) / 3
            count += 1
            within2 += max(d) <= 2
    return {"mean_abs_outside": round(total / max(count, 1), 2), "within_2_outside": round(within2 / max(count, 1), 4),
            "returned_size": list(fill.size), "resized_to_compare": resized}


def lama(case, out: Path) -> Image.Image:
    model = out / "LaMa.mlmodelc"
    if not model.exists():
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(ROOT / "Models" / "LaMa.mlpackage"), str(out)],
                       check=True, capture_output=True)
    tool = out / "lama"
    if not tool.exists():
        subprocess.run(["swiftc", "-O", str(Path(__file__).with_name("lama.swift")), "-o", str(tool)], check=True)
    raw = case["folder"] / "lama-raw.png"
    start = time.time()
    subprocess.run([str(tool), str(model), str(case["folder"] / "crop.png"), str(case["folder"] / "mask.png"), str(raw)], check=True)
    case["lama_seconds"] = round(time.time() - start, 1)
    return Image.open(raw)


def find_image(node):
    """The first {"type": "image", "data": …} in a response, wherever it is."""
    if isinstance(node, dict):
        if node.get("type") == "image" and isinstance(node.get("data"), str):
            return node
        for value in node.values():
            found = find_image(value)
            if found:
                return found
    elif isinstance(node, list):
        for value in node:
            found = find_image(value)
            if found:
                return found
    return None


def gemini(case, key: str, thinking: str):
    item = lambda mime, data, role: {"type": "image", "mime_type": mime, "data": base64.b64encode(data).decode(),
                                     "annotations": [{"type": "image_metadata", "reference_type": role}]}
    mask_png = io.BytesIO()
    case["mask"].save(mask_png, "PNG")
    body = {
        "model": GEMINI_MODEL,
        "input": [item("image/jpeg", case["jpeg"], "base_image"), item("image/png", mask_png.getvalue(), "mask"),
                  {"type": "text", "text": case["prompt"]}],
        "response_modalities": ["text", "image"],
        "generation_config": {"thinking_level": thinking},
        "response_format": {"type": "image", "mime_type": "image/png", "image_size": "2K", "aspect_ratio": "1:1"},
        "store": False,
    }
    request = urllib.request.Request(GEMINI_URL, data=json.dumps(body).encode(), method="POST", headers={
        "x-goog-api-key": key, "Content-Type": "application/json", "Api-Revision": "2026-05-20"})
    start = time.time()
    try:
        with urllib.request.urlopen(request, timeout=300) as response:
            reply = json.load(response)
    except urllib.error.HTTPError as error:
        (case["folder"] / "gemini-error.json").write_bytes(error.read())
        case["gemini_error"] = f"HTTP {error.code}"
        return None
    case["gemini_seconds"] = round(time.time() - start, 1)
    image = find_image(reply)
    # Keep the reply minus the image data, for the usage numbers and any text the model added.
    if image:
        data = image.pop("data")
    (case["folder"] / "gemini-reply.json").write_text(json.dumps(reply, indent=1))
    if not image:
        case["gemini_error"] = "no image in the reply"
        return None
    return Image.open(io.BytesIO(base64.b64decode(data)))


def sheet(cases, out: Path):
    panel, label = 512, 28
    columns = ["crop", "mask", "LaMa (on device)", "Gemini"]
    image = Image.new("RGB", (panel * 4 + 30, (panel + label) * len(cases)), "white")
    draw = ImageDraw.Draw(image)
    for row, case in enumerate(cases):
        y = row * (panel + label)
        crop = case["crop"].resize((panel, panel), Image.LANCZOS)
        tint = Image.composite(Image.new("RGB", crop.size, (255, 0, 80)), crop, case["mask"].resize(crop.size).point(lambda v: v // 2))
        panels = [crop, tint, case.get("lama_composite"), case.get("gemini_composite")]
        for column, (title, picture) in enumerate(zip(columns, panels)):
            x = column * (panel + 10)
            if picture is not None:
                image.paste(picture.resize((panel, panel), Image.LANCZOS), (x, y + label))
            note = case.get("gemini_error", "") if column == 3 and picture is None else ""
            draw.text((x + 4, y + 6), f"{case['name']}: {title} {note}".strip(), fill="black")
    image.save(out / "sheet.jpg", quality=90)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--key-file", type=Path, help="a file holding a paid-tier Gemini API key")
    parser.add_argument("--thinking", default="medium", choices=["minimal", "medium", "high"])
    parser.add_argument("--only", nargs="*", help="case names to run")
    parser.add_argument("--skip-lama", action="store_true")
    parser.add_argument("--out", type=Path, default=ROOT / "build" / "cloud-inpaint")
    args = parser.parse_args()
    key = args.key_file.read_text().strip() if args.key_file else None
    out = args.out
    out.mkdir(parents=True, exist_ok=True)

    renders, cases, results = {}, [], []
    for spec in CASES:
        if args.only and spec[0] not in args.only:
            continue
        case = prepare(spec, out, renders)
        print(f"{case['name']}: crop {case['crop_px']} px, sent at {SEND}", flush=True)
        if not args.skip_lama:
            fill = lama(case, out)
            case["lama_composite"] = composite(fill, case)
            case["lama_composite"].save(case["folder"] / "lama.png")
        if key:
            fill = gemini(case, key, args.thinking)
            if fill is not None:
                fill.save(case["folder"] / "gemini-raw.png")
                case["gemini_preservation"] = preservation(fill, case)
                case["gemini_composite"] = composite(fill, case)
                case["gemini_composite"].save(case["folder"] / "gemini.png")
            print(f"  gemini: {case.get('gemini_seconds', '-')} s {case.get('gemini_error', '')} "
                  f"{case.get('gemini_preservation', '')}", flush=True)
        cases.append(case)
        results.append({k: case[k] for k in ("name", "raw", "prompt", "crop_px") if k in case}
                       | {k: case[k] for k in ("lama_seconds", "gemini_seconds", "gemini_error", "gemini_preservation") if k in case})
    sheet(cases, out)
    (out / "results.json").write_text(json.dumps({"thinking": args.thinking, "model": GEMINI_MODEL, "cases": results}, indent=1))
    print(out / "sheet.jpg")


if __name__ == "__main__":
    sys.exit(main())
