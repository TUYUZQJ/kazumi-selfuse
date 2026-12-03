import 'package:flutter/material.dart';

extension ImageExtension on num {
  int? cacheSize(BuildContext context) {
    if (!isFinite || this <= 0) {
      return null;
    }
    final size = (this * MediaQuery.devicePixelRatioOf(context)).round();
    return size > 0 ? size : 1;
  }
}
