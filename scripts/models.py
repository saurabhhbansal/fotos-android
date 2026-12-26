"""Fetches the models for searching by sentence, people and text in pictures, and puts them where the app expects them.

    python3 -m venv .models && .models/bin/pip install -r scripts/models.txt && .models/bin/python scripts/models.py

Without them the app still builds; search by sentence, people and text in pictures stay off.

clip-picture, clip-text  OpenCLIP ViT-B/32 of LAION, trained on LAION-2B (MIT), exported by onnx-community. Not Apple's
                         MobileCLIP, which the iPhone app has: its license is for research only.
clip.merges              OpenAI's CLIP (MIT)
faces                    YuNet of OpenCV Zoo (MIT)
identity                 GhostFaceNetV1 1.3-1 of HamadYA/GhostFaceNets (MIT), as in the iPhone app
text-lines, text-letters PP-OCR of PaddleOCR (Apache-2.0), exported by RapidOCR
"""
import gzip, hashlib, json, os, shutil, sys, tempfile, urllib.request

import numpy as np

HUB = "https://huggingface.co"
CLIP = f"{HUB}/onnx-community/CLIP-ViT-B-32-laion2B-s34B-b79K-ONNX/resolve/de693d0c5a5b263ae94ece9bf751e0cda14305d8/onnx"
OCR = f"{HUB}/SWHL/RapidOCR/resolve/1cfba2e90fc938db55889873735088de210cc173"
FILES = {
    "clip": (f"{CLIP}/model.onnx", "2cf072dd3df318189ec5d0c0e93b7a277279c10cd7838ff5593c6d93485a790e"),
    "faces": ("https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx",
              "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4"),
    "identity": ("https://github.com/HamadYA/GhostFaceNets/releases/download/v1.2/GhostFaceNet_W1.3_S1_ArcFace.h5",
                 "e4182ca2470dac3eb79974f4d5d54f2abdf66d7e231c6f3df4059a90bded1271"),
    "text-lines": (f"{OCR}/PP-OCRv4/ch_PP-OCRv4_det_infer.onnx", "d2a7720d45a54257208b1e13e36a8479894cb74155a5efe29462512d42f49da9"),
    "text-letters": (f"{OCR}/PP-OCRv3/en_PP-OCRv3_rec_infer.onnx", "ef7abd8bd3629ae57ea2c28b425c1bd258a871b93fd2fe7c433946ade9b5d9ea"),
}
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../mobile/android/app/src/main/assets/models")


def fetch(name, folder):
    url, digest = FILES[name]
    path = os.path.join(folder, name)
    urllib.request.urlretrieve(url, path)
    found = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if found != digest:
        sys.exit(f"{name}: unexpected file {found}")
    return path


def clip(source, picture, sentence):
    """Apart, as the app needs one or the other, and with one byte a weight instead of four.

    Pictures are looked at by the thousand: that part also calculates in bytes, which is quicker and takes less memory
    (cosine to the original 0.97 to 0.995). Sentences suffer from that, so there the weights only lie on disk as bytes
    (0.999)."""
    import onnx
    from onnx import helper, numpy_helper
    from onnx.utils import Extractor
    from onnxruntime.quantization import QuantType, quantize_dynamic
    parts = Extractor(onnx.load(source))
    onnx.save(parts.extract_model(["pixel_values"], ["image_embeds"]), picture + ".full")
    quantize_dynamic(picture + ".full", picture, per_channel=True, op_types_to_quantize=["MatMul", "Gemm"], weight_type=QuantType.QInt8)

    model = parts.extract_model(["input_ids", "attention_mask"], ["text_embeds"])
    graph = model.graph
    first = []
    for table in list(graph.initializer):
        weights = numpy_helper.to_array(table)
        if weights.dtype != np.float32 or weights.ndim != 2 or weights.size < 100_000:
            continue
        axis = 0 if "embed" in table.name else 1  # a scale for each word, or for each column of a matrix
        scale = np.maximum(abs(weights).max(1 - axis, keepdims=True), 1e-8) / 127
        graph.initializer.remove(table)
        graph.initializer.extend([
            numpy_helper.from_array(np.round(weights / scale).astype(np.int8), table.name + "_bytes"),
            numpy_helper.from_array(scale.reshape(-1).astype(np.float32), table.name + "_scale"),
        ])
        first.append(helper.make_node("DequantizeLinear", [table.name + "_bytes", table.name + "_scale"], [table.name], axis=axis))
    # sentences come one at a time and always with all 77 places
    graph.input.remove(next(i for i in graph.input if i.name == "attention_mask"))
    first += [
        helper.make_node("Shape", ["input_ids"], ["all_places"]),
        helper.make_node("ConstantOfShape", ["all_places"], ["attention_mask"],
                         value=helper.make_tensor("one", onnx.TensorProto.INT64, [1], [1])),
    ]
    for node in reversed(first):
        graph.node.insert(0, node)
    onnx.checker.check_model(model)
    onnx.save(model, sentence)


def identity(source, target):
    """The Keras file is read directly and rebuilt in PyTorch, as `face-model.py` of the iPhone app does. The vector is
    the sum for the face and its mirror image; its length tells how clear the face is."""
    import h5py, onnx, torch
    from onnxconverter_common import float16
    same = torch.nn.functional

    class Net(torch.nn.Module):
        def __init__(self):
            super().__init__()
            file = h5py.File(source, "r")
            self.layers = json.loads(file.attrs["model_config"])["config"]["layers"]
            for layer in self.layers:
                group = file["model_weights"][layer["name"]]
                for weight in group.attrs["weight_names"]:
                    weight = weight.decode() if isinstance(weight, bytes) else weight
                    value = torch.tensor(np.array(group[weight], dtype=np.float32))
                    kind = weight.split("/")[-1].split(":")[0]
                    if kind == "kernel": value = value.permute(3, 2, 0, 1)
                    elif kind == "depthwise_kernel": value = value.permute(2, 3, 0, 1)
                    elif kind == "alpha": value = value.reshape(-1)
                    self.register_buffer(f"{layer['name']}__{kind}", value.contiguous())

        def weight(self, layer, kind): return getattr(self, f"{layer}__{kind}", None)

        @staticmethod
        def pad(x, kernel, stride):
            sides = []
            for size, k, s in ((x.shape[3], kernel[1], stride[1]), (x.shape[2], kernel[0], stride[0])):
                total = max((-(-int(size) // s) - 1) * s + k - int(size), 0)
                sides += [total // 2, total - total // 2]  # the odd pixel goes to the end
            return same.pad(x, sides) if any(sides) else x

        def plain(self, x):
            out = {}
            for layer in self.layers:
                kind, name, config = layer["class_name"], layer["name"], layer["config"]
                args = [out[i[0]] for i in layer["inbound_nodes"][0]] if layer["inbound_nodes"] else [x]
                a = args[0]
                if kind in ("InputLayer", "Reshape"): y = a
                elif kind in ("Conv2D", "DepthwiseConv2D"):
                    w = self.weight(name, "kernel" if kind == "Conv2D" else "depthwise_kernel")
                    if config["padding"] == "same": a = self.pad(a, w.shape[2:], config["strides"])
                    y = same.conv2d(a, w, self.weight(name, "bias"), stride=tuple(config["strides"]),
                                    groups=1 if kind == "Conv2D" else w.shape[0])
                elif kind == "BatchNormalization":
                    y = same.batch_norm(a, self.weight(name, "moving_mean"), self.weight(name, "moving_variance"),
                                        self.weight(name, "gamma"), self.weight(name, "beta"), training=False, eps=config["epsilon"])
                elif kind == "PReLU": y = same.prelu(a, self.weight(name, "alpha"))
                elif kind == "Concatenate": y = torch.cat(args, 1)
                elif kind == "Add": y = args[0] + args[1]
                elif kind == "Multiply": y = args[0] * args[1]
                elif kind == "GlobalAveragePooling2D": y = a.mean((2, 3), keepdim=True)
                elif kind == "Flatten": y = a.flatten(1)
                elif kind == "Activation" and config["activation"] == "hard_sigmoid": y = torch.clamp(a * 0.2 + 0.5, 0, 1)
                elif kind == "Activation" and config["activation"] == "linear": y = a
                else: raise ValueError(f"layer {kind}")
                out[name] = y
            return y

        def forward(self, x):
            x = (x - 127.5) * 0.0078125
            return self.plain(x) + self.plain(torch.flip(x, [3]))

    with torch.no_grad():
        torch.onnx.export(Net().eval(), torch.rand(1, 3, 112, 112) * 255, target, input_names=["face"],
                          output_names=["embedding"], opset_version=17, dynamo=False)
    onnx.save(float16.convert_float_to_float16(onnx.load(target), keep_io_types=True), target)


def main():
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        for name in FILES:
            names = ["clip-picture", "clip-text"] if name == "clip" else [name]
            if all(os.path.exists(os.path.join(OUT, f"{part}.onnx")) for part in names):
                continue
            path = fetch(name, folder)
            made = [os.path.join(folder, f"{part}.onnx") for part in names]
            if name == "clip": clip(path, *made)
            elif name == "identity": identity(path, *made)
            else: made = [path]
            for part, file in zip(names, made):
                target = os.path.join(OUT, f"{part}.onnx")
                shutil.copy(file, target)
                print(f"{part}: {os.path.getsize(target) / 1e6:.1f} MB")
    with gzip.open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "clip.merges.gz")) as source:
        open(os.path.join(OUT, "clip.merges"), "wb").write(source.read())


if __name__ == "__main__":
    main()
