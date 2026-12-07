import csv
import io
import random
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

import cv2
from PIL import Image

ROOT = Path(r"D:\_fan_win_ds")
CLASSES = {
    "/m/03ldnb": 0,   # Ceiling fan -> fan
    "/m/02x984l": 0,  # Mechanical fan -> fan
    "/m/0d4v4": 1,    # Window -> window
}
NEG_CLASSES = {"/m/02dgv", "/m/01g317", "/m/01mzpv"}

VAL_URL = "https://storage.googleapis.com/openimages/v5/validation-annotations-bbox.csv"
TEST_URL = "https://storage.googleapis.com/openimages/v5/test-annotations-bbox.csv"
TRAIN_URL = "https://storage.googleapis.com/openimages/v6/oidv6-train-annotations-bbox.csv"


def parse_csv(url, split_name, max_per_class):
    boxes = defaultdict(list)
    neg_ids = set()
    req = urllib.request.urlopen(url, timeout=60)
    reader = csv.reader(io.TextIOWrapper(req, encoding="utf-8"))
    header = next(reader)
    idx_id = header.index("ImageID")
    idx_lbl = header.index("LabelName")
    idx_xmin = header.index("XMin")
    idx_xmax = header.index("XMax")
    idx_ymin = header.index("YMin")
    idx_ymax = header.index("YMax")
    idx_dep = header.index("IsDepiction") if "IsDepiction" in header else None

    class_imgs = defaultdict(set)
    for row in reader:
        lbl = row[idx_lbl]
        img_id = row[idx_id]
        if lbl in CLASSES:
            if idx_dep is not None and row[idx_dep] == "1":
                continue
            cls_id = CLASSES[lbl]
            if img_id not in boxes and len(class_imgs[cls_id]) >= max_per_class[cls_id]:
                if all(len(class_imgs[c]) >= max_per_class[c] for c in max_per_class):
                    break
                continue
            xmin = float(row[idx_xmin])
            xmax = float(row[idx_xmax])
            ymin = float(row[idx_ymin])
            ymax = float(row[idx_ymax])
            w = max(0.0, min(1.0, xmax) - max(0.0, xmin))
            h = max(0.0, min(1.0, ymax) - max(0.0, ymin))
            cx = max(0.0, min(1.0, (xmin + xmax) / 2.0))
            cy = max(0.0, min(1.0, (ymin + ymax) / 2.0))
            if w > 0.03 and h > 0.03:
                boxes[img_id].append((cls_id, cx, cy, w, h))
                class_imgs[cls_id].add(img_id)
        elif lbl in NEG_CLASSES and len(neg_ids) < 200 and split_name == "test":
            neg_ids.add(img_id)

    return boxes, neg_ids


def download_one(item):
    split, img_id, lbl_lines, subset = item
    img_path = ROOT / "images" / subset / f"{img_id}.jpg"
    lbl_path = ROOT / "labels" / subset / f"{img_id}.txt"
    if img_path.exists() and lbl_path.exists():
        return True
    url = f"https://s3.amazonaws.com/open-images-dataset/{split}/{img_id}.jpg"
    try:
        data = urllib.request.urlopen(url, timeout=20).read()
        im = Image.open(io.BytesIO(data)).convert("RGB")
        im.thumbnail((640, 640))
        im.save(img_path, format="JPEG", quality=90)
        lbl_path.write_text("\n".join(lbl_lines), encoding="utf-8")
        return True
    except Exception:
        return False


def add_room_frames():
    img_dir = ROOT / "images" / "train"
    lbl_dir = ROOT / "labels" / "train"
    cap = cv2.VideoCapture(
        r"C:\Users\Mahin Al Hasan\.gemini\antigravity\brain\4a6aa4d7-9d28-4269-b1bd-cb95bd50c6db\.user_uploaded\media_1796298509742_30371437.mp4"
    )
    samples = [
        (0.0, ["1 0.225 0.120 0.350 0.240"]),
        (1.0, ["0 0.195 0.045 0.390 0.090", "1 0.825 0.115 0.350 0.230"]),
        (2.0, ["0 0.115 0.055 0.230 0.110", "0 0.740 0.040 0.520 0.080"]),
        (3.0, ["0 0.620 0.050 0.440 0.100", "1 0.260 0.370 0.140 0.220"]),
    ]
    for t, lines in samples:
        cap.set(cv2.CAP_PROP_POS_MSEC, t * 1000)
        ok, im = cap.read()
        if ok:
            h, w = im.shape[:2]
            s = 640.0 / max(h, w)
            im = cv2.resize(im, (int(w * s), int(h * s)))
            stem = f"f_{t:.1f}".replace(".", "_")
            for rep in range(3):
                cv2.imwrite(str(img_dir / f"room_{stem}_{rep}.jpg"), im)
                (lbl_dir / f"room_{stem}_{rep}.txt").write_text("\n".join(lines), encoding="utf-8")


def main():
    for subset in ("train", "val"):
        (ROOT / "images" / subset).mkdir(parents=True, exist_ok=True)
        (ROOT / "labels" / subset).mkdir(parents=True, exist_ok=True)

    print("Parsing Open Images validation...")
    val_boxes, _ = parse_csv(VAL_URL, "validation", {0: 60, 1: 120})
    print(f"Val images: {len(val_boxes)}")

    print("Parsing Open Images test...")
    test_boxes, neg_ids = parse_csv(TEST_URL, "test", {0: 150, 1: 350})
    print(f"Test images: {len(test_boxes)}, neg candidates: {len(neg_ids)}")

    print("Streaming Open Images train for extra fans...")
    train_boxes, _ = parse_csv(TRAIN_URL, "train", {0: 350, 1: 150})
    print(f"Train images: {len(train_boxes)}")

    neg_clean = [nid for nid in neg_ids if nid not in test_boxes]
    random.seed(42)
    random.shuffle(neg_clean)
    neg_train = neg_clean[:80]
    neg_val = neg_clean[80:105]

    tasks = []
    for img_id, blist in val_boxes.items():
        lines = [f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in blist]
        tasks.append(("validation", img_id, lines, "val"))
    for img_id in neg_val:
        tasks.append(("test", img_id, [], "val"))

    for img_id, blist in test_boxes.items():
        lines = [f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in blist]
        tasks.append(("test", img_id, lines, "train"))
    for img_id, blist in train_boxes.items():
        lines = [f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in blist]
        tasks.append(("train", img_id, lines, "train"))
    for img_id in neg_train:
        tasks.append(("test", img_id, [], "train"))

    print(f"Downloading {len(tasks)} images...")
    ok = 0
    with ThreadPoolExecutor(max_workers=16) as pool:
        futs = [pool.submit(download_one, t) for t in tasks]
        for i, fut in enumerate(as_completed(futs), 1):
            if fut.result():
                ok += 1
            if i % 200 == 0:
                print(f"Progress: {i}/{len(tasks)} (ok={ok})")

    add_room_frames()
    yaml_text = (
        f"path: {ROOT.as_posix()}\n"
        "train: images/train\n"
        "val: images/val\n"
        "names:\n"
        "  0: fan\n"
        "  1: window\n"
    )
    (ROOT / "data.yaml").write_text(yaml_text, encoding="utf-8")
    print(f"Dataset ready: {ok}/{len(tasks)} images at {ROOT}")


if __name__ == "__main__":
    main()
