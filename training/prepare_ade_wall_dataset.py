import random
import subprocess
import zipfile
from pathlib import Path

import cv2
import numpy as np

WORK = Path(r"D:\_wall_ds")
ADE_ZIP = WORK / "ADEChallengeData2016.zip"
ADE_URL = "https://huggingface.co/datasets/Gofinge/ADEChallengeData2016/resolve/main/ADEChallengeData2016.zip"


def download_ade():
    WORK.mkdir(parents=True, exist_ok=True)
    if ADE_ZIP.exists() and ADE_ZIP.stat().st_size > 900_000_000:
        print(f"Using cached {ADE_ZIP}")
        return
    print(f"Downloading {ADE_URL} ...")
    subprocess.run(
        ["curl.exe", "-L", "-C", "-", "--retry", "5", "-o", str(ADE_ZIP), ADE_URL],
        check=True,
    )
    print("Download complete.")


def mask_to_yolo_boxes(mask, cls_ids, out_cls, min_area_frac, min_dim_frac):
    binary = np.isin(mask, cls_ids).astype(np.uint8)
    if binary.sum() == 0:
        return []
    h, w = binary.shape
    img_area = float(h * w)
    # Merge small gaps inside a single wall/door/stair region
    k = max(3, int(min(h, w) * 0.015) | 1)
    kernel = np.ones((k, k), np.uint8)
    closed = cv2.morphologyEx(binary, cv2.MORPH_CLOSE, kernel)
    num, labels, stats, _ = cv2.connectedComponentsWithStats(closed, connectivity=8)
    boxes = []
    for i in range(1, num):
        x, y, bw, bh, area = stats[i]
        if area / img_area < min_area_frac:
            continue
        if (bw / w) < min_dim_frac or (bh / h) < min_dim_frac:
            continue
        cx = (x + bw / 2.0) / w
        cy = (y + bh / 2.0) / h
        boxes.append((out_cls, cx, cy, bw / w, bh / h))
    return boxes


def process_split(zf, img_prefix, ann_prefix, out_split, max_images, seed=42):
    out_img = WORK / "images" / out_split
    out_lbl = WORK / "labels" / out_split
    out_img.mkdir(parents=True, exist_ok=True)
    out_lbl.mkdir(parents=True, exist_ok=True)

    ann_names = sorted(
        n for n in zf.namelist() if n.startswith(ann_prefix) and n.endswith(".png")
    )
    random.seed(seed)
    random.shuffle(ann_names)

    # ADE20K 1-indexed class IDs (0 is background):
    # 1: wall, 15: door, 54: stairs, 60: stairway/staircase, 122: step/stair
    DOOR_IDS = [15]
    STAIR_IDS = [54, 60, 122]
    WALL_IDS = [1]

    door_count = 0
    stair_count = 0
    wall_count = 0
    saved = 0

    # First pass prioritizes door & stairs images, then adds wall-only / indoor-outdoor scenes
    selected_door_stair = []
    selected_other = []

    for ann_name in ann_names:
        if len(selected_door_stair) >= max_images and len(selected_other) >= max_images:
            break
        stem = Path(ann_name).stem
        img_name = f"{img_prefix}{stem}.jpg"
        if img_name not in zf.NameToInfo:
            continue
        ann_bytes = zf.read(ann_name)
        mask = cv2.imdecode(np.frombuffer(ann_bytes, np.uint8), cv2.IMREAD_UNCHANGED)
        if mask is None:
            continue
        unique_ids = set(np.unique(mask).tolist())
        has_door_or_stair = bool(unique_ids.intersection(DOOR_IDS + STAIR_IDS))
        if has_door_or_stair:
            selected_door_stair.append((img_name, mask))
        elif len(selected_other) < max_images // 2:
            selected_other.append((img_name, mask))

    combined = selected_door_stair[: int(max_images * 0.7)] + selected_other
    combined = combined[:max_images]

    for img_name, mask in combined:
        boxes = []
        boxes.extend(mask_to_yolo_boxes(mask, DOOR_IDS, 0, 0.008, 0.04))
        boxes.extend(mask_to_yolo_boxes(mask, STAIR_IDS, 1, 0.010, 0.05))
        boxes.extend(mask_to_yolo_boxes(mask, WALL_IDS, 2, 0.035, 0.12))

        img_bytes = zf.read(img_name)
        im = cv2.imdecode(np.frombuffer(img_bytes, np.uint8), cv2.IMREAD_COLOR)
        if im is None:
            continue
        h, w = im.shape[:2]
        scale = 640.0 / max(h, w)
        if scale < 1.0:
            im = cv2.resize(im, (int(w * scale), int(h * scale)))

        stem = Path(img_name).stem
        cv2.imwrite(str(out_img / f"ade_{stem}.jpg"), im)
        lines = [f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in boxes]
        (out_lbl / f"ade_{stem}.txt").write_text("\n".join(lines), encoding="utf-8")

        for c, *_ in boxes:
            if c == 0:
                door_count += 1
            elif c == 1:
                stair_count += 1
            elif c == 2:
                wall_count += 1
        saved += 1

    print(
        f"{out_split}: saved {saved} images "
        f"(door={door_count}, stairs={stair_count}, wall={wall_count})"
    )


def add_user_samples():
    out_img = WORK / "images" / "train"
    out_lbl = WORK / "labels" / "train"

    # Add open doorway frames from the room video
    cap = cv2.VideoCapture(
        r"C:\Users\Mahin Al Hasan\.gemini\antigravity\brain\4a6aa4d7-9d28-4269-b1bd-cb95bd50c6db\.user_uploaded\media_1796298509742_30371437.mp4"
    )
    door_boxes = [
        (5.8, [(0, 0.095, 0.38, 0.19, 0.76), (2, 0.595, 0.45, 0.81, 0.90)]),
        (6.4, [(0, 0.23, 0.385, 0.46, 0.77), (2, 0.73, 0.45, 0.54, 0.90)]),
        (7.0, [(0, 0.33, 0.385, 0.66, 0.77), (2, 0.83, 0.45, 0.34, 0.90)]),
        (7.6, [(0, 0.39, 0.405, 0.78, 0.81)]),
        (8.2, [(0, 0.44, 0.43, 0.88, 0.86)]),
    ]
    for t, blist in door_boxes:
        cap.set(cv2.CAP_PROP_POS_MSEC, t * 1000)
        ok, f = cap.read()
        if ok:
            h, w = f.shape[:2]
            s = 640.0 / max(h, w)
            f = cv2.resize(f, (int(w * s), int(h * s)))
            txt = "\n".join(f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in blist)
            for rep in range(3):
                name = f"lab_door_{t:.1f}_{rep}".replace(".", "_")
                cv2.imwrite(str(out_img / f"{name}.jpg"), f)
                (out_lbl / f"{name}.txt").write_text(txt, encoding="utf-8")

    # Add user's two wall photos (indoor flat wall + outdoor boundary wall)
    wall_samples = [
        (
            r"C:\Users\Mahin Al Hasan\.gemini\antigravity\brain\4a6aa4d7-9d28-4269-b1bd-cb95bd50c6db\.user_uploaded\media_1796308975768_e8df130a.jpg",
            "2 0.500000 0.500000 0.980000 0.980000",
            "user_wall_indoor",
        ),
        (
            r"C:\Users\Mahin Al Hasan\.gemini\antigravity\brain\4a6aa4d7-9d28-4269-b1bd-cb95bd50c6db\.user_uploaded\media_1796308975777_5e2fcf23.jpg",
            "2 0.460000 0.520000 0.780000 0.700000",
            "user_wall_outdoor",
        ),
    ]
    for path, lbl, stem in wall_samples:
        im = cv2.imread(path)
        if im is not None:
            h, w = im.shape[:2]
            s = 640.0 / max(h, w)
            if s < 1.0:
                im = cv2.resize(im, (int(w * s), int(h * s)))
            for rep in range(3):
                cv2.imwrite(str(out_img / f"{stem}_{rep}.jpg"), im)
                (out_lbl / f"{stem}_{rep}.txt").write_text(lbl, encoding="utf-8")
    print("Added user video & wall photos.")


def main():
    download_ade()
    with zipfile.ZipFile(ADE_ZIP, "r") as zf:
        has_root = any(n.startswith("ADEChallengeData2016/") for n in zf.namelist()[:20])
        prefix = "ADEChallengeData2016/" if has_root else ""
        process_split(
            zf,
            f"{prefix}images/training/",
            f"{prefix}annotations/training/",
            "train",
            max_images=1200,
            seed=42,
        )
        process_split(
            zf,
            f"{prefix}images/validation/",
            f"{prefix}annotations/validation/",
            "val",
            max_images=250,
            seed=99,
        )
    if ADE_ZIP.exists():
        ADE_ZIP.unlink()

    add_user_samples()
    yaml_text = (
        f"path: {WORK.as_posix()}\n"
        "train: images/train\n"
        "val: images/val\n"
        "names:\n"
        "  0: door\n"
        "  1: stairs\n"
        "  2: wall\n"
    )
    (WORK / "data.yaml").write_text(yaml_text, encoding="utf-8")
    print("Dataset ready at", WORK)


if __name__ == "__main__":
    main()
