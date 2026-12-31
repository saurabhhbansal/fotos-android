import 'dart:ui';

/// A line of text on a picture, or a QR code. The corners are where it is read from the top left one on, going round the
/// way a clock does, from 0 to 1.
typedef PictureMark = ({String text, List<Offset> corners});

/// What can be read on a picture
class PictureText {
  final List<PictureMark> lines;
  final List<PictureMark> codes;

  const PictureText({this.lines = const [], this.codes = const []});

  bool get isEmpty => lines.isEmpty && codes.isEmpty;
}
