import 'platform.dart';

/// "Size of items" in Display Properties. Android draws the desktop at the
/// chosen size (see DeskScale.kt); it is kept separately for the tablet screen
/// and for Samsung DeX.
class UiScale {
  UiScale._();
  static final UiScale instance = UiScale._();

  static const choices = <double>[0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0];

  double value = 1.0;
  bool inDex = false;

  Future<void> refresh() async {
    value = await DeskPlatform.getScale();
    inDex = await DeskPlatform.inDex();
  }

  Future<void> set(double v) async {
    value = v;
    await DeskPlatform.setScale(v);
  }
}

String scaleLabel(double v) {
  final pct = '${(v * 100).round()}%';
  if (v == 1.0) return '$pct (Normal)';
  if (v == 1.25) return '$pct (Large)';
  if (v >= 1.5) return '$pct (Extra Large)';
  if (v < 1.0) return '$pct (Small)';
  return pct;
}
