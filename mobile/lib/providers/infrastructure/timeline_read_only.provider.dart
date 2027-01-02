import 'package:hooks_riverpod/hooks_riverpod.dart';

/// A timeline that only shows: nothing in it can be chosen. Set by `Timeline(readOnly: true)`.
final timelineReadOnlyProvider = Provider<bool>((_) => false);
