import 'package:flutter/widgets.dart';

extension CloseRoute<T> on ModalRoute<T> {
  /// Closes this page or dialog and no other. After something that took a while it can be closed already, or not be the one
  /// on top any more.
  void close([T? result]) {
    if (isCurrent) {
      navigator?.pop(result);
    } else if (isActive) {
      navigator?.removeRoute(this, result);
    }
  }
}
