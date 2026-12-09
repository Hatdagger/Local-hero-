import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'desktop_icons.dart' show XpPopupItem, xpPopup;
import 'platform.dart';
import 'window_manager.dart';
import 'xp_theme.dart';

/// One Android volume (media, ringtone, ...).
class StreamVolume {
  const StreamVolume(this.value, this.max, this.muted);
  final int value;
  final int max;
  final bool muted;
  static const none = StreamVolume(0, 1, false);
}

const kStreams = {
  'music': 'Media',
  'ring': 'Ringtone',
  'notification': 'Notifications',
  'alarm': 'Alarms',
  'system': 'System',
};

/// The tablet's volumes, kept in step with the volume keys and Android.
class DeskVolume extends ChangeNotifier {
  DeskVolume._();
  static final instance = DeskVolume._();

  final Map<String, StreamVolume> streams = {};
  bool popupOpen = false;
  Timer? _debounce;
  String? _dragging;

  StreamVolume get media => streams['music'] ?? StreamVolume.none;

  Future<void> refresh() async {
    final m = await DeskPlatform.soundLevels();
    if (m.isEmpty) return;
    for (final e in m.entries) {
      if (e.key == _dragging) continue; // don't fight the slider being dragged
      streams[e.key] = StreamVolume(
        (e.value['value'] as num?)?.toInt() ?? 0,
        ((e.value['max'] as num?)?.toInt() ?? 1).clamp(1, 1000),
        e.value['muted'] == true,
      );
    }
    notifyListeners();
  }

  /// Android tells us something changed; several of these come at once.
  void changedOutside() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), refresh);
  }

  Future<void> set(String stream, int value, {bool dragging = false}) async {
    final cur = streams[stream] ?? StreamVolume.none;
    final v = value.clamp(0, cur.max);
    _dragging = dragging ? stream : null;
    streams[stream] = StreamVolume(v, cur.max, v == 0 ? cur.muted : false);
    notifyListeners();
    await DeskPlatform.setVolume(stream, v);
    if (!dragging) unawaited(refresh());
  }

  Future<void> setMute(String stream, bool on) async {
    final cur = streams[stream] ?? StreamVolume.none;
    streams[stream] = StreamVolume(cur.value, cur.max, on);
    notifyListeners();
    await DeskPlatform.setMute(stream, on);
    unawaited(refresh());
  }

  /// Mouse wheel over the tray icon: one step up or down.
  Future<void> step(int by) => set('music', media.value + by);

  void openPopup() {
    popupOpen = true;
    notifyListeners();
    unawaited(refresh());
  }

  void closePopup() {
    if (!popupOpen) return;
    popupOpen = false;
    notifyListeners();
  }
}

IconData volumeIcon(StreamVolume v) {
  if (v.muted || v.value == 0) return Icons.volume_off;
  if (v.value * 2 < v.max) return Icons.volume_down;
  return Icons.volume_up;
}

// ======================================================================
// The speaker in the tray.

class TrayVolumeIcon extends StatelessWidget {
  const TrayVolumeIcon({super.key, required this.wm});
  final WindowManager wm;

  @override
  Widget build(BuildContext context) {
    final vol = DeskVolume.instance;
    return ListenableBuilder(
      listenable: vol,
      builder: (context, _) {
        final m = vol.media;
        final pct = (m.value * 100 / m.max).round();
        return Tooltip(
          message: m.muted ? 'Volume: muted' : 'Volume: $pct%',
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) unawaited(vol.step(e.scrollDelta.dy > 0 ? -1 : 1));
            },
            child: GestureDetector(
              onTap: () => vol.popupOpen ? vol.closePopup() : vol.openPopup(),
              onDoubleTap: () {
                vol.closePopup();
                wm.open(volumeControlWindow());
              },
              onSecondaryTapUp: (d) => _menu(context, d.globalPosition),
              onLongPressStart: (d) => _menu(context, d.globalPosition),
              child: Icon(volumeIcon(m), size: 17, color: Colors.white),
            ),
          ),
        );
      },
    );
  }

  void _menu(BuildContext context, Offset at) {
    final vol = DeskVolume.instance;
    vol.closePopup();
    unawaited(xpPopup(context, at, [
      XpPopupItem('Open Volume Control', () => wm.open(volumeControlWindow()), bold: true),
      XpPopupItem(vol.media.muted ? 'Unmute' : 'Mute', () => vol.setMute('music', !vol.media.muted)),
      const XpPopupItem.sep(),
      XpPopupItem('Adjust Audio Properties', DeskPlatform.soundSettings),
    ]));
  }
}

/// The little box above the tray: one slider and Mute.
class VolumePopup extends StatelessWidget {
  const VolumePopup({super.key, required this.wm});
  final WindowManager wm;

  @override
  Widget build(BuildContext context) {
    final vol = DeskVolume.instance;
    return ListenableBuilder(
      listenable: vol,
      builder: (context, _) {
        final m = vol.media;
        return Container(
          width: 76,
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFE1),
            border: Border.all(color: const Color(0xFF808080)),
            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 4, offset: Offset(2, 2))],
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Volume', style: Xp.text),
            const SizedBox(height: 4),
            _VerticalSlider(stream: 'music', v: m, height: 120),
            const SizedBox(height: 4),
            _MuteBox(stream: 'music', v: m),
          ]),
        );
      },
    );
  }
}

class _VerticalSlider extends StatelessWidget {
  const _VerticalSlider({required this.stream, required this.v, this.height = 120});
  final String stream;
  final StreamVolume v;
  final double height;

  @override
  Widget build(BuildContext context) {
    final vol = DeskVolume.instance;
    return SizedBox(
      height: height,
      width: 40,
      child: RotatedBox(
        quarterTurns: 3,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            activeTrackColor: const Color(0xFF7F9DB9),
            inactiveTrackColor: const Color(0xFFD4D0C8),
            thumbColor: const Color(0xFF3D7BD7),
            overlayShape: SliderComponentShape.noOverlay,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.2),
            activeTickMarkColor: const Color(0xFF555555),
            inactiveTickMarkColor: const Color(0xFF888888),
          ),
          child: Slider(
            value: v.value.toDouble().clamp(0, v.max.toDouble()),
            min: 0,
            max: v.max.toDouble(),
            divisions: v.max <= 30 ? v.max : null,
            onChanged: (x) => unawaited(vol.set(stream, x.round(), dragging: true)),
            onChangeEnd: (x) => unawaited(vol.set(stream, x.round())),
          ),
        ),
      ),
    );
  }
}

class _MuteBox extends StatelessWidget {
  const _MuteBox({required this.stream, required this.v});
  final String stream;
  final StreamVolume v;

  @override
  Widget build(BuildContext context) {
    return XpCheck(label: 'Mute', value: v.muted, onChanged: (on) => DeskVolume.instance.setMute(stream, on));
  }
}

// ======================================================================
// Volume Control window: a column per Android volume.

const kVolumeControlId = 'volumecontrol';

DeskWindow volumeControlWindow() => DeskWindow(
      id: kVolumeControlId,
      title: 'Volume Control',
      icon: Icons.volume_up,
      size: const Size(460, 300),
      resizable: false,
      canMaximize: false,
      content: (c, w) => const _VolumeControl(),
    );

class _VolumeControl extends StatefulWidget {
  const _VolumeControl();

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  @override
  void initState() {
    super.initState();
    unawaited(DeskVolume.instance.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final vol = DeskVolume.instance;
    return ListenableBuilder(
      listenable: vol,
      builder: (context, _) => Container(
        color: Xp.face,
        padding: const EdgeInsets.all(8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Row(children: [
              for (final (i, e) in kStreams.entries.indexed) ...[
                if (i > 0) const VerticalDivider(width: 10, color: Color(0xFFACA899)),
                Expanded(
                  child: Column(children: [
                    Text(e.value, style: i == 0 ? Xp.textBold : Xp.text, textAlign: TextAlign.center),
                    const SizedBox(height: 6),
                    Text('Volume:', style: Xp.textGrey.copyWith(fontSize: 11)),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) => _VerticalSlider(
                          stream: e.key,
                          v: vol.streams[e.key] ?? StreamVolume.none,
                          height: box.maxHeight,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _MuteBox(stream: e.key, v: vol.streams[e.key] ?? StreamVolume.none),
                  ]),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 6),
          Row(children: [
            const Expanded(
              child: Text('Ringtone and notifications can be locked by Do Not Disturb.', style: Xp.textGrey),
            ),
            XpButton(label: 'Android Sound Settings...', onPressed: DeskPlatform.soundSettings),
          ]),
        ]),
      ),
    );
  }
}
