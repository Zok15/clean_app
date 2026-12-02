# Third-party models and notices

Clean Photos performs inference locally. The app downloads model weights only when the corresponding AI option is used; user photos are not sent over the network.

* Face detector: OpenCV Zoo YuNet, `face_detection_yunet_2023mar.onnx`. Source: <https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet>. MIT license, see the model repository.
* Bird detector: OpenCV Zoo YOLOX-S, `object_detection_yolox_2022nov.onnx`. Source: <https://github.com/opencv/opencv_zoo/tree/main/models/object_detection_yolox>. Apache-2.0 license, see the model repository.
* Bird eye keypoint model: `cub200_keypoint_resnet50.onnx`, from SuperPicky-models. Source and GPL-3.0 license: <https://github.com/jamesphotography/SuperPicky-models>.
* Runtime: Python, NumPy, and OpenCV headless are installed from PyPI in a per-user virtual environment and remain under their respective licenses.

Model weights are served by their upstream projects and remain subject to the licenses and terms provided there. The bird eye keypoint model is approximately 99 MB. It is a research model trained on CUB-200 bird images; performance on distant, unusual, or low-light wildlife images can vary. A model abstention does not mean that the eyes are in focus.
