import 'package:immich_mobile/drime/smart/onnx.dart';

/// The models in the app (`scripts/models.py` fetches them): name → what goes in and what comes out
const smartModels = <String, ({String input, List<String> outputs})>{
  'clip-picture': (input: 'pixel_values', outputs: ['image_embeds']),
  'clip-text': (input: 'input_ids', outputs: ['text_embeds']),
  'faces': (
    input: 'input',
    outputs: [
      ...['cls_8', 'cls_16', 'cls_32', 'obj_8', 'obj_16', 'obj_32'],
      ...['bbox_8', 'bbox_16', 'bbox_32', 'kps_8', 'kps_16', 'kps_32'],
    ],
  ),
  'identity': (input: 'face', outputs: ['embedding']),
  'text-lines': (input: 'x', outputs: ['sigmoid_0.tmp_0']),
  'text-letters': (input: 'x', outputs: ['softmax_2.tmp_0']),
};

OnnxModel openSmartModel(Onnx onnx, OnnxFile file, String name, {int threads = 2}) {
  final (:input, :outputs) = smartModels[name]!;
  return OnnxModel(onnx, file, input: input, outputs: outputs, threads: threads);
}
