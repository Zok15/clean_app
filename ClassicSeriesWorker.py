# SPDX-License-Identifier: GPL-3.0-only
"""Geometric verification for near-duplicate burst candidates; no learned models."""
import json
import sys
from pathlib import Path


def main():
    import cv2
    import numpy as np
    manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8-sig"))
    output = Path(sys.argv[2])
    orb = cv2.ORB_create(nfeatures=700, scaleFactor=1.2, nlevels=5, fastThreshold=12)
    matcher = cv2.BFMatcher(cv2.NORM_HAMMING)
    images = {}
    features = {}

    def get_features(path):
        if path in features:
            return features[path]
        try:
            image_bytes = np.fromfile(path, dtype=np.uint8)
            image = cv2.imdecode(image_bytes, cv2.IMREAD_GRAYSCALE) if image_bytes.size else None
        except OSError:
            image = None
        if image is None:
            value = (None, None)
        else:
            value = orb.detectAndCompute(image, None)
        images[path] = image
        features[path] = value
        return value

    matches_out = []
    for group_index, group in enumerate(manifest.get("groups", [])):
        paths = group.get("paths", [])
        pair_indices = group.get("pairs", [])
        for index_a, index_b in pair_indices:
            path_a, path_b = paths[index_a], paths[index_b]
            keypoints_a, descriptors_a = get_features(path_a)
            keypoints_b, descriptors_b = get_features(path_b)
            if descriptors_a is None or descriptors_b is None:
                continue
            if len(descriptors_a) < 12 or len(descriptors_b) < 12:
                continue
            try:
                neighbours = matcher.knnMatch(descriptors_a, descriptors_b, k=2)
                good = [pair[0] for pair in neighbours if len(pair) == 2 and pair[0].distance < 0.75 * pair[1].distance]
                if len(good) < 12:
                    continue
                source = np.float32([keypoints_a[m.queryIdx].pt for m in good]).reshape(-1, 1, 2)
                target = np.float32([keypoints_b[m.trainIdx].pt for m in good]).reshape(-1, 1, 2)
                _, inliers = cv2.findHomography(source, target, cv2.RANSAC, 3.0)
                if inliers is None:
                    continue
                selected = source[inliers.ravel() != 0, 0, :]
                image = images[path_a]
                if image is None:
                    continue
                cells = {(min(3, int(x * 4 / image.shape[1])), min(3, int(y * 4 / image.shape[0]))) for x, y in selected}
                inlier_count = len(selected)
                ratio = inlier_count / len(good)
                if inlier_count >= 12 and ratio >= 0.35 and len(cells) >= 3:
                    matches_out.append([group_index, index_a, index_b])
            except (cv2.error, ValueError, IndexError):
                continue
        images.clear()
        features.clear()

    output.write_text(json.dumps({"matches": matches_out}, separators=(",", ":")), encoding="utf-8")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(2)
