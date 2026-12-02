#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Offline face and bird eye-focus pass for Clean Photos.

Model weights are downloaded on first use into the user's LocalAppData folder.
Photos and previews are never uploaded.
"""
import json
import os
import sys
import urllib.request
from pathlib import Path

MODEL_ROOT = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "CleanPhotos" / "VisionModels"
FACE_URL = "https://github.com/opencv/opencv_zoo/raw/refs/heads/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx"
BIRD_BOX_URL = "https://github.com/opencv/opencv_zoo/raw/refs/heads/main/models/object_detection_yolox/object_detection_yolox_2022nov.onnx"
BIRD_EYE_URL = "https://huggingface.co/jamesphotography/SuperPicky-models/resolve/main/cub200_keypoint_resnet50.onnx"


def fetch(url, name):
    dest = MODEL_ROOT / name
    if dest.exists() and dest.stat().st_size > 100_000:
        return dest
    MODEL_ROOT.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".download")
    request = urllib.request.Request(url, headers={"User-Agent": "CleanPhotos/1.0"})
    with urllib.request.urlopen(request, timeout=90) as response, tmp.open("wb") as out:
        while True:
            block = response.read(1024 * 1024)
            if not block:
                break
            out.write(block)
    if tmp.stat().st_size < 100_000:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("Загруженная модель слишком мала: " + name)
    tmp.replace(dest)
    return dest


def sharpness(gray, x, y, radius):
    import cv2
    h, w = gray.shape[:2]
    x0, y0 = max(0, int(x-radius)), max(0, int(y-radius))
    x1, y1 = min(w, int(x+radius)), min(h, int(y+radius))
    if x1 - x0 < 9 or y1 - y0 < 9:
        return None
    crop = gray[y0:y1, x0:x1]
    return float(cv2.Laplacian(crop, cv2.CV_64F).var())


def faces(preview, detector):
    import cv2
    image = cv2.imread(str(preview))
    if image is None:
        return None, "Не удалось прочитать превью"
    h, w = image.shape[:2]
    detector.setInputSize((w, h))
    _, found = detector.detect(image)
    if found is None or len(found) == 0:
        return None, "Портрет не найден"
    if len(found) != 1:
        return None, "Групповой кадр: проверка глаз не применяется"
    f = found[0]
    fw, fh = float(f[2]), float(f[3])
    if fw < 90 or fh < 90:
        return None, "Лицо слишком мелкое для надёжной проверки глаз"
    eyes = [(float(f[4]), float(f[5])), (float(f[6]), float(f[7]))]
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    scores = [sharpness(gray, x, y, max(5, fw * .055)) for x, y in eyes]
    if any(v is None for v in scores):
        return None, "Глаза недостаточно видны для оценки"
    # Conservative fixed threshold for 1000px cached previews. Only two clearly
    # soft eye regions are flagged; uncertain detections are left untouched.
    if max(scores) < 28:
        return True, "Одиночный портрет: оба глаза имеют очень низкую локальную резкость"
    return None, "Одиночный портрет: глаза не выглядят явно нерезкими"


def yolox_birds(image, net):
    """OpenCV Zoo YOLOX-S inference; returns bird boxes on the preview image."""
    import cv2
    import numpy as np
    h, w = image.shape[:2]
    size = 640
    scale = min(size / w, size / h)
    rw, rh = int(round(w * scale)), int(round(h * scale))
    resized = cv2.resize(image, (rw, rh))
    canvas = np.full((size, size, 3), 114, dtype=np.uint8)
    px, py = (size-rw)//2, (size-rh)//2
    canvas[py:py+rh, px:px+rw] = resized
    rgb = cv2.cvtColor(canvas, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
    mean = np.array([.485, .456, .406], np.float32)
    std = np.array([.229, .224, .225], np.float32)
    blob = ((rgb - mean) / std).transpose(2, 0, 1)[None, ...]
    net.setInput(blob)
    out = net.forward(net.getUnconnectedOutLayersNames())[0]
    strides = [8, 16, 32]
    grids, expanded = [], []
    for stride in strides:
        n = size // stride
        xv, yv = np.meshgrid(np.arange(n), np.arange(n))
        grids.append(np.stack((xv, yv), 2).reshape(1, -1, 2))
        expanded.append(np.full((1, n*n, 1), stride))
    grid = np.concatenate(grids, 1)
    stride = np.concatenate(expanded, 1)
    det = out[0].copy()
    det[:, :2] = (det[:, :2] + grid[0]) * stride[0]
    det[:, 2:4] = np.exp(det[:, 2:4]) * stride[0]
    scores = det[:, 4] * det[:, 5+14]  # COCO class 14 = bird
    candidates = np.where(scores >= .45)[0]
    boxes, confs = [], []
    for i in candidates:
        cx, cy, bw, bh = det[i, :4]
        x = (cx - bw/2 - px) / scale
        y = (cy - bh/2 - py) / scale
        boxes.append([int(x), int(y), int(bw/scale), int(bh/scale)])
        confs.append(float(scores[i]))
    keep = cv2.dnn.NMSBoxes(boxes, confs, .45, .5) if boxes else []
    return [boxes[int(i)] for i in np.array(keep).reshape(-1)]


def bird(preview, box_net, eye_net):
    import cv2
    import numpy as np
    image = cv2.imread(str(preview))
    if image is None:
        return None, "Не удалось прочитать превью"
    boxes = yolox_birds(image, box_net)
    if len(boxes) != 1:
        return None, "Птица не найдена однозначно"
    x, y, w, h = boxes[0]
    ih, iw = image.shape[:2]
    x0, y0, x1, y1 = max(0,x), max(0,y), min(iw,x+w), min(ih,y+h)
    if x1-x0 < 80 or y1-y0 < 80:
        return None, "Птица слишком мелкая для проверки глаз"
    crop = cv2.cvtColor(cv2.resize(image[y0:y1, x0:x1], (416, 416)), cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
    mean = np.array([.485,.456,.406],np.float32); std=np.array([.229,.224,.225],np.float32)
    blob = (((crop-mean)/std).transpose(2,0,1))[None,...]
    eye_net.setInput(blob)
    outs=eye_net.forward(eye_net.getUnconnectedOutLayersNames())
    flat=[np.asarray(o).reshape(-1) for o in outs]
    # Released model emits 6 normalized coordinates and 3 visibility values.
    coord=next((a for a in flat if a.size==6),None)
    vis=next((a for a in flat if a.size==3),None)
    if coord is None or vis is None:
        raise RuntimeError("Неожиданный формат bird-eye модели")
    points=coord.reshape(3,2); visible=vis
    eye_ids=[i for i in (0,1) if visible[i] >= .3]
    if not eye_ids:
        return None, "Глаз птицы не виден модели"
    gray=cv2.cvtColor(image,cv2.COLOR_BGR2GRAY); scores=[]
    for i in eye_ids:
        ex=x0+float(points[i][0])*(x1-x0); ey=y0+float(points[i][1])*(y1-y0)
        scores.append(sharpness(gray,ex,ey,max(5,min(x1-x0,y1-y0)*.045)))
    scores=[s for s in scores if s is not None]
    if not scores:
        return None, "Недостаточно деталей глаза птицы"
    if max(scores) < 22:
        return True, "Птица найдена: видимый глаз имеет очень низкую локальную резкость"
    return None, "Птица найдена: глаз не выглядит явно нерезким"


def main():
    import cv2  # noqa: F401
    manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8-sig"))
    output = Path(sys.argv[2])
    face_detector = None
    box_net = eye_net = None
    if manifest["face"]:
        face_model = fetch(FACE_URL, "face_detection_yunet_2023mar.onnx")
        face_detector = cv2.FaceDetectorYN_create(str(face_model), "", (320, 320), 0.85, 0.3, 5000)
    if manifest["bird"]:
        box_model = fetch(BIRD_BOX_URL, "object_detection_yolox_2022nov.onnx")
        eye_model = fetch(BIRD_EYE_URL, "cub200_keypoint_resnet50.onnx")
        box_net = cv2.dnn.readNet(str(box_model))
        eye_net = cv2.dnn.readNet(str(eye_model))
    result=[]
    for item in manifest["items"]:
        record={"path":item["path"],"delete":False,"reason":""}
        try:
            messages=[]
            if manifest["face"]:
                flagged, msg=faces(item["preview"],face_detector)
                if flagged: record["delete"]=True
                if msg: messages.append(msg)
            if manifest["bird"]:
                flagged, msg=bird(item["preview"],box_net,eye_net)
                if flagged: record["delete"]=True
                if msg: messages.append(msg)
            record["reason"]="; ".join(messages)
        except Exception as exc:
            record["reason"]="AI не смог уверенно оценить глаза: " + str(exc)
            record["delete"]=False
        result.append(record)
    output.write_text(json.dumps({"results":result},ensure_ascii=False),encoding="utf-8")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(str(exc),file=sys.stderr)
        sys.exit(2)
