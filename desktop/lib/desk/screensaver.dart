import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'lock_screen.dart';
import 'media_player.dart' show DeskPlayer;
import 'platform.dart';
import 'window_manager.dart';
import 'xp_theme.dart';

// ======================================================================
// Settings + the idle timer.

enum SaverKind { none, starfield, slideshow, clock }

const kSaverNames = {
  SaverKind.none: '(None)',
  SaverKind.starfield: 'Starfield',
  SaverKind.slideshow: 'Picture Slideshow',
  SaverKind.clock: 'Clock, Music & Clips',
};

const _imageExt = {'.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp'};
const _videoExt = {'.mp4', '.m4v', '.webm', '.mkv', '.3gp', '.mov'};
const _audioExt = {'.mp3', '.m4a', '.aac', '.ogg', '.opus', '.flac', '.wav'};

/// Files in [dir] (not sub-folders) with one of [ext], sorted by name.
List<String> filesIn(String? dir, Set<String> ext) {
  if (dir == null || dir.isEmpty) return const [];
  try {
    final d = Directory(dir);
    if (!d.existsSync()) return const [];
    final out = <String>[
      for (final e in d.listSync())
        if (e is File && ext.contains(_ext(e.path))) e.path,
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  } catch (_) {
    return const [];
  }
}

String _ext(String p) {
  final dot = p.lastIndexOf('.');
  return dot < 0 ? '' : p.substring(dot).toLowerCase();
}

class ScreenSaver extends ChangeNotifier {
  ScreenSaver._();
  static final instance = ScreenSaver._();

  SaverKind kind = SaverKind.starfield;
  int waitMinutes = 10;
  bool lockOnResume = false;

  // Starfield
  int starSpeed = 2; // 1..5
  int starCount = 2; // 1..3 (few / normal / lots)

  // Slideshow
  String picturesDir = '';
  int slideSeconds = 6;
  bool slideShuffle = true;
  String slideMusic = ''; // a file or a folder; empty = quiet

  // Clock, music & clips
  String clockMusic = ''; // a file or a folder
  String clipsDir = '';
  String nightClipsDir = ''; // optional: used between nightFrom and nightTo
  int nightFrom = 22;
  int nightTo = 6;
  int clipSeconds = 5;
  bool clock24h = false;

  /// Showing right now (null = not).
  SaverKind? running;
  bool _preview = false;
  Timer? _idle;
  DateTime _last = DateTime.now();

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    kind = SaverKind.values.asNameMap()[p.getString('saver.kind') ?? ''] ?? SaverKind.starfield;
    waitMinutes = (p.getInt('saver.wait') ?? 10).clamp(1, 120);
    lockOnResume = p.getBool('saver.lock') ?? false;
    starSpeed = (p.getInt('saver.starSpeed') ?? 2).clamp(1, 5);
    starCount = (p.getInt('saver.starCount') ?? 2).clamp(1, 3);
    picturesDir = p.getString('saver.picDir') ?? '';
    slideSeconds = (p.getInt('saver.slideSec') ?? 6).clamp(2, 60);
    slideShuffle = p.getBool('saver.shuffle') ?? true;
    slideMusic = p.getString('saver.slideMusic') ?? '';
    clockMusic = p.getString('saver.clockMusic') ?? '';
    clipsDir = p.getString('saver.clipsDir') ?? '';
    nightClipsDir = p.getString('saver.nightDir') ?? '';
    nightFrom = (p.getInt('saver.nightFrom') ?? 22).clamp(0, 23);
    nightTo = (p.getInt('saver.nightTo') ?? 6).clamp(0, 23);
    clipSeconds = (p.getInt('saver.clipSec') ?? 5).clamp(2, 30);
    clock24h = p.getBool('saver.24h') ?? false;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('saver.kind', kind.name);
    await p.setInt('saver.wait', waitMinutes);
    await p.setBool('saver.lock', lockOnResume);
    await p.setInt('saver.starSpeed', starSpeed);
    await p.setInt('saver.starCount', starCount);
    await p.setString('saver.picDir', picturesDir);
    await p.setInt('saver.slideSec', slideSeconds);
    await p.setBool('saver.shuffle', slideShuffle);
    await p.setString('saver.slideMusic', slideMusic);
    await p.setString('saver.clockMusic', clockMusic);
    await p.setString('saver.clipsDir', clipsDir);
    await p.setString('saver.nightDir', nightClipsDir);
    await p.setInt('saver.nightFrom', nightFrom);
    await p.setInt('saver.nightTo', nightTo);
    await p.setInt('saver.clipSec', clipSeconds);
    await p.setBool('saver.24h', clock24h);
    notifyListeners();
    poke();
  }

  /// Night time for the night clips (the hours can wrap past midnight).
  bool isNight(int hour) =>
      nightFrom <= nightTo ? hour >= nightFrom && hour < nightTo : hour >= nightFrom || hour < nightTo;

  /// Starts watching for the user going idle.
  void start() {
    HardwareKeyboard.instance.addHandler(_onKey);
    _idle ??= Timer.periodic(const Duration(seconds: 5), (_) => _check());
  }

  bool _onKey(KeyEvent e) {
    if (running != null) {
      stop();
      return true; // the key that wakes it doesn't also type somewhere
    }
    poke();
    return false;
  }

  /// Something happened: the user is here.
  void poke() => _last = DateTime.now();

  void _check() {
    if (running != null || kind == SaverKind.none) return;
    final p = DeskPlayer.instance;
    if (p.isVideo && p.playing) {
      poke(); // watching a video
      return;
    }
    if (DateTime.now().difference(_last) >= Duration(minutes: waitMinutes)) _show(kind, preview: false);
  }

  void preview(SaverKind k) => _show(k, preview: true);

  void _show(SaverKind k, {required bool preview}) {
    if (k == SaverKind.none) return;
    running = k;
    _preview = preview;
    unawaited(DeskPlatform.keepScreenOn(true));
    notifyListeners();
  }

  void stop() {
    if (running == null) return;
    running = null;
    poke();
    unawaited(DeskPlatform.keepScreenOn(false));
    if (lockOnResume && !_preview) DeskLock.instance.lock();
    notifyListeners();
  }
}

// ======================================================================
// The full-screen layer.

/// Covers everything while a screen saver runs. Any key, click, touch or
/// real mouse movement ends it.
class ScreenSaverLayer extends StatefulWidget {
  const ScreenSaverLayer({super.key});

  @override
  State<ScreenSaverLayer> createState() => _ScreenSaverLayerState();
}

class _ScreenSaverLayerState extends State<ScreenSaverLayer> {
  final _s = ScreenSaver.instance;
  Offset? _firstHover;
  DateTime _shownAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _s.addListener(_changed);
  }

  @override
  void dispose() {
    _s.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    _firstHover = null;
    _shownAt = DateTime.now();
    setState(() {});
  }

  void _wake() {
    // Ignore the click that started a preview.
    if (DateTime.now().difference(_shownAt) < const Duration(milliseconds: 700)) return;
    _s.stop();
  }

  @override
  Widget build(BuildContext context) {
    final k = _s.running;
    if (k == null) return const SizedBox.shrink();
    final saver = switch (k) {
      SaverKind.starfield => Starfield(speed: _s.starSpeed, density: _s.starCount),
      SaverKind.slideshow => const _Slideshow(),
      SaverKind.clock => const _ClockClips(),
      SaverKind.none => const SizedBox.shrink(),
    };
    return MouseRegion(
      cursor: SystemMouseCursors.none,
      onHover: (e) {
        final first = _firstHover ??= e.position;
        if ((e.position - first).distance > 12) _wake();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _wake(),
        onPointerSignal: (_) => _wake(),
        child: ColoredBox(color: Colors.black, child: SizedBox.expand(child: saver)),
      ),
    );
  }
}

// ======================================================================
// Starfield.

class Starfield extends StatefulWidget {
  const Starfield({super.key, this.speed = 2, this.density = 2});
  final int speed;
  final int density;

  @override
  State<Starfield> createState() => _StarfieldState();
}

class _Star {
  double x = 0, y = 0, z = 0, pz = 0;
}

class _StarfieldState extends State<Starfield> with SingleTickerProviderStateMixin {
  final _rnd = Random();
  late final Ticker _ticker;
  final _stars = <_Star>[];
  Duration _prev = Duration.zero;
  final _frame = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    final n = [0, 150, 320, 600][widget.density.clamp(1, 3)];
    for (var i = 0; i < n; i++) {
      _stars.add(_reset(_Star(), anyDepth: true));
    }
    _ticker = createTicker(_tick)..start();
  }

  _Star _reset(_Star s, {bool anyDepth = false}) {
    s.x = (_rnd.nextDouble() * 2 - 1);
    s.y = (_rnd.nextDouble() * 2 - 1);
    s.z = anyDepth ? _rnd.nextDouble() * 0.95 + 0.05 : 1;
    s.pz = s.z;
    return s;
  }

  void _tick(Duration t) {
    final dt = ((t - _prev).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _prev = t;
    final v = 0.12 * widget.speed;
    for (final s in _stars) {
      s.pz = s.z;
      s.z -= v * dt;
      if (s.z <= 0.02) _reset(s);
    }
    _frame.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _StarPainter(_stars, _frame), child: const SizedBox.expand());
}

class _StarPainter extends CustomPainter {
  _StarPainter(this.stars, Listenable repaint) : super(repaint: repaint);
  final List<_Star> stars;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final scale = max(size.width, size.height) * 0.5;
    final p = Paint()..strokeCap = StrokeCap.round;
    for (final s in stars) {
      final a = Offset(c.dx + s.x / s.z * scale, c.dy + s.y / s.z * scale);
      final b = Offset(c.dx + s.x / s.pz * scale, c.dy + s.y / s.pz * scale);
      final bright = (1 - s.z).clamp(0.0, 1.0);
      p
        ..color = Color.lerp(const Color(0xFF404040), Colors.white, bright)!
        ..strokeWidth = 0.6 + bright * 2.4;
      canvas.drawLine(b, a, p);
    }
  }

  @override
  bool shouldRepaint(_StarPainter old) => false;
}

// ======================================================================
// Music for the slideshow and clock savers (a file, or shuffle a folder).

class _SaverMusic {
  _SaverMusic(this.source);
  final String source;
  AudioPlayer? _player;
  final _rnd = Random();
  List<String> _list = const [];
  bool _resumeDesk = false;
  StreamSubscription<void>? _done;

  Future<void> start() async {
    if (source.isEmpty) return;
    if (FileSystemEntity.isDirectorySync(source)) {
      _list = filesIn(source, _audioExt).toList()..shuffle(_rnd);
    } else if (File(source).existsSync()) {
      _list = [source];
    }
    if (_list.isEmpty) return;
    final desk = DeskPlayer.instance;
    if (desk.playing && !desk.isVideo) {
      _resumeDesk = true;
      await desk.pause();
    }
    try {
      final player = _player = AudioPlayer();
      await player.setReleaseMode(_list.length == 1 ? ReleaseMode.loop : ReleaseMode.stop);
      var i = 0;
      _done = player.onPlayerComplete.listen((_) {
        i = (i + 1) % _list.length;
        unawaited(player.play(DeviceFileSource(_list[i])));
      });
      await player.play(DeviceFileSource(_list[0]));
    } catch (_) {}
  }

  Future<void> stop() async {
    await _done?.cancel();
    final player = _player;
    _player = null;
    try {
      await player?.stop();
      await player?.dispose();
    } catch (_) {}
    if (_resumeDesk) unawaited(DeskPlayer.instance.toggle());
  }
}

// ======================================================================
// Picture slideshow (cross-fades with a slow zoom).

class _Slideshow extends StatefulWidget {
  const _Slideshow();

  @override
  State<_Slideshow> createState() => _SlideshowState();
}

class _SlideshowState extends State<_Slideshow> {
  final _s = ScreenSaver.instance;
  late final List<String> _pics;
  late final _SaverMusic _music;
  Timer? _timer;
  int _i = 0;

  @override
  void initState() {
    super.initState();
    _pics = filesIn(_s.picturesDir, _imageExt).toList();
    if (_s.slideShuffle) _pics.shuffle();
    _music = _SaverMusic(_s.slideMusic);
    unawaited(_music.start());
    if (_pics.length > 1) {
      _timer = Timer.periodic(Duration(seconds: _s.slideSeconds), (_) => setState(() => _i = (_i + 1) % _pics.length));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_music.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_pics.isEmpty) {
      return const _Notice('Pick a pictures folder for the slideshow in Display Properties > Screen Saver.');
    }
    final path = _pics[_i];
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 1200),
      child: TweenAnimationBuilder<double>(
        key: ValueKey('$_i:$path'),
        tween: Tween(begin: 1.0, end: 1.08),
        duration: Duration(seconds: _s.slideSeconds + 2),
        builder: (context, z, child) => Transform.scale(scale: z, child: child),
        child: Image.file(File(path),
            fit: BoxFit.contain,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, __, ___) => const SizedBox.expand()),
      ),
    );
  }
}

// ======================================================================
// Clock, music and short clips, taking turns.

class _ClockClips extends StatefulWidget {
  const _ClockClips();

  @override
  State<_ClockClips> createState() => _ClockClipsState();
}

class _ClockClipsState extends State<_ClockClips> {
  final _s = ScreenSaver.instance;
  final _rnd = Random();
  late final List<String> _clips;
  late final List<String> _nightClips;
  late final _SaverMusic _music;
  Timer? _tick;
  Timer? _turn;
  VideoPlayerController? _clip;
  bool _showClip = false;
  int _next = 0;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clips = filesIn(_s.clipsDir, _videoExt).toList()..shuffle(_rnd);
    _nightClips = filesIn(_s.nightClipsDir, _videoExt).toList()..shuffle(_rnd);
    _music = _SaverMusic(_s.clockMusic);
    unawaited(_music.start());
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final n = DateTime.now();
      if (n.second != _now.second) setState(() => _now = n);
    });
    _scheduleTurn();
  }

  void _scheduleTurn() {
    _turn?.cancel();
    if (_clips.isEmpty && _nightClips.isEmpty) return;
    _turn = Timer(Duration(seconds: _s.clipSeconds), () async {
      if (!mounted) return;
      if (_showClip) {
        setState(() => _showClip = false);
        final old = _clip;
        _clip = null;
        await old?.dispose();
      } else {
        await _playClip();
      }
      if (mounted) _scheduleTurn();
    });
  }

  Future<void> _playClip() async {
    final night = _nightClips.isNotEmpty && (_clips.isEmpty || _s.isNight(DateTime.now().hour));
    final list = night ? _nightClips : _clips;
    final path = list[_next % list.length];
    _next++;
    final c = VideoPlayerController.file(File(path), videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    try {
      await c.initialize();
      await c.setVolume(0);
      final len = c.value.duration;
      final room = len - Duration(seconds: _s.clipSeconds);
      if (room > Duration.zero) await c.seekTo(room * _rnd.nextDouble());
      await c.play();
    } catch (_) {
      await c.dispose();
      return;
    }
    if (!mounted) {
      await c.dispose();
      return;
    }
    setState(() {
      _clip = c;
      _showClip = true;
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _turn?.cancel();
    unawaited(_clip?.dispose());
    unawaited(_music.stop());
    super.dispose();
  }

  String _two(int v) => v.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final c = _clip;
    final h = _s.clock24h ? _now.hour : (_now.hour % 12 == 0 ? 12 : _now.hour % 12);
    final time = '${_s.clock24h ? _two(h) : h}:${_two(_now.minute)}:${_two(_now.second)}';
    const days = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
    const months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
    final clock = Container(
      key: const ValueKey('clock'),
      color: const Color(0xFFF4F1EA),
      alignment: Alignment.center,
      child: LayoutBuilder(builder: (context, box) {
        final big = min(box.maxWidth / 6.2, box.maxHeight / 2.6);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Text(time,
              style: TextStyle(
                fontSize: big,
                fontWeight: FontWeight.w300,
                letterSpacing: big * 0.04,
                color: const Color(0xFF1A1A1A),
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
          if (!_s.clock24h)
            Text(_now.hour < 12 ? 'AM' : 'PM',
                style: TextStyle(fontSize: big * 0.18, letterSpacing: 6, color: const Color(0xFFC8102E))),
          SizedBox(height: big * 0.15),
          Text('${days[_now.weekday - 1]}  ${months[_now.month - 1]} ${_now.day}  ${_now.year}',
              style: TextStyle(fontSize: big * 0.16, letterSpacing: big * 0.03, color: const Color(0xFF555555))),
        ]);
      }),
    );
    final clipView = c == null
        ? const SizedBox.expand(key: ValueKey('none'))
        : ColoredBox(
            key: ValueKey(c),
            color: Colors.black,
            child: Center(child: AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c))),
          );
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: _showClip && c != null ? clipView : clock,
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
        child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 18)),
      );
}

// ======================================================================
// Settings window (Display Properties > Screen Saver...).

const kScreenSaverId = 'screensaver';

DeskWindow screenSaverWindow() => DeskWindow(
      id: kScreenSaverId,
      title: 'Screen Saver',
      icon: Icons.nights_stay,
      size: const Size(440, 560),
      resizable: false,
      canMaximize: false,
      content: (c, w) => _SaverSettings(w: w),
    );

class _SaverSettings extends StatefulWidget {
  const _SaverSettings({required this.w});
  final DeskWindow w;

  @override
  State<_SaverSettings> createState() => _SaverSettingsState();
}

class _SaverSettingsState extends State<_SaverSettings> {
  final _s = ScreenSaver.instance;

  void _set(VoidCallback f) {
    setState(f);
    unawaited(_s.save());
  }

  Future<String?> _pickFolder() async {
    try {
      return await FilePicker.platform.getDirectoryPath();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _pickSong() async {
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.audio);
      return r?.files.single.path;
    } catch (_) {
      return null;
    }
  }

  Widget _stepper(String label, int value, int lo, int hi, ValueChanged<int> on, {String unit = ''}) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: Xp.text),
      const SizedBox(width: 6),
      XpButton(label: '-', minWidth: 26, onPressed: value > lo ? () => on(value - 1) : null),
      Container(
        width: 44,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 3),
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
        child: Text('$value', style: Xp.text),
      ),
      XpButton(label: '+', minWidth: 26, onPressed: value < hi ? () => on(value + 1) : null),
      if (unit.isNotEmpty) ...[const SizedBox(width: 6), Text(unit, style: Xp.text)],
    ]);
  }

  Widget _pathRow(String label, String value, String empty, List<Widget> buttons) {
    final name = value.isEmpty ? empty : value.split('/').where((e) => e.isNotEmpty).lastOrNull ?? value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Xp.text),
        const SizedBox(height: 3),
        Row(children: [
          Expanded(
            child: Tooltip(
              message: value,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
                child: Text(name, style: value.isEmpty ? Xp.textGrey : Xp.text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
          for (final b in buttons) ...[const SizedBox(width: 4), b],
        ]),
      ]),
    );
  }

  List<Widget> _options() {
    switch (_s.kind) {
      case SaverKind.none:
        return [const Text('No screen saver.', style: Xp.textGrey)];
      case SaverKind.starfield:
        return [
          _stepper('Speed:', _s.starSpeed, 1, 5, (v) => _set(() => _s.starSpeed = v)),
          const SizedBox(height: 6),
          _stepper('Stars:', _s.starCount, 1, 3, (v) => _set(() => _s.starCount = v), unit: '(few to lots)'),
        ];
      case SaverKind.slideshow:
        final n = filesIn(_s.picturesDir, _imageExt).length;
        return [
          _pathRow('Pictures folder${_s.picturesDir.isEmpty ? '' : ' ($n pictures)'}:', _s.picturesDir, 'Not chosen', [
            XpButton(
                label: 'Browse...',
                onPressed: () async {
                  final d = await _pickFolder();
                  if (d != null) _set(() => _s.picturesDir = d);
                }),
          ]),
          _pathRow('Music (optional):', _s.slideMusic, 'None', [
            XpButton(
                label: 'Song...',
                minWidth: 50,
                onPressed: () async {
                  final f = await _pickSong();
                  if (f != null) _set(() => _s.slideMusic = f);
                }),
            XpButton(
                label: 'Folder...',
                minWidth: 50,
                onPressed: () async {
                  final d = await _pickFolder();
                  if (d != null) _set(() => _s.slideMusic = d);
                }),
            XpButton(label: 'None', minWidth: 40, onPressed: () => _set(() => _s.slideMusic = '')),
          ]),
          _stepper('Each picture for', _s.slideSeconds, 2, 60, (v) => _set(() => _s.slideSeconds = v), unit: 'seconds'),
          const SizedBox(height: 6),
          XpCheck(label: 'Shuffle', value: _s.slideShuffle, onChanged: (v) => _set(() => _s.slideShuffle = v)),
        ];
      case SaverKind.clock:
        final n = filesIn(_s.clipsDir, _videoExt).length;
        return [
          _pathRow('Music:', _s.clockMusic, 'None', [
            XpButton(
                label: 'Song...',
                minWidth: 50,
                onPressed: () async {
                  final f = await _pickSong();
                  if (f != null) _set(() => _s.clockMusic = f);
                }),
            XpButton(
                label: 'Folder...',
                minWidth: 50,
                onPressed: () async {
                  final d = await _pickFolder();
                  if (d != null) _set(() => _s.clockMusic = d);
                }),
            XpButton(label: 'None', minWidth: 40, onPressed: () => _set(() => _s.clockMusic = '')),
          ]),
          _pathRow('Video clips folder${_s.clipsDir.isEmpty ? '' : ' ($n videos)'}:', _s.clipsDir, 'None (clock only)', [
            XpButton(
                label: 'Browse...',
                onPressed: () async {
                  final d = await _pickFolder();
                  if (d != null) _set(() => _s.clipsDir = d);
                }),
            XpButton(label: 'None', minWidth: 40, onPressed: () => _set(() => _s.clipsDir = '')),
          ]),
          _pathRow('Night clips folder (optional):', _s.nightClipsDir, 'None', [
            XpButton(
                label: 'Browse...',
                onPressed: () async {
                  final d = await _pickFolder();
                  if (d != null) _set(() => _s.nightClipsDir = d);
                }),
            XpButton(label: 'None', minWidth: 40, onPressed: () => _set(() => _s.nightClipsDir = '')),
          ]),
          if (_s.nightClipsDir.isNotEmpty) ...[
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
              _stepper('Night from', _s.nightFrom, 0, 23, (v) => _set(() => _s.nightFrom = v), unit: ':00'),
              _stepper('to', _s.nightTo, 0, 23, (v) => _set(() => _s.nightTo = v), unit: ':00'),
            ]),
            const SizedBox(height: 6),
          ],
          _stepper('Clock and clips take turns every', _s.clipSeconds, 2, 30, (v) => _set(() => _s.clipSeconds = v),
              unit: 's'),
          const SizedBox(height: 6),
          XpCheck(label: '24-hour clock', value: _s.clock24h, onChanged: (v) => _set(() => _s.clock24h = v)),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    return Container(
      color: Xp.face,
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // A little monitor showing the saver.
        Center(
          child: Container(
            width: 200,
            height: 140,
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 18),
            decoration: BoxDecoration(
              color: const Color(0xFFCFCBC0),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xFF8B8878)),
            ),
            child: ClipRect(
              child: ColoredBox(
                color: Colors.black,
                child: _s.kind == SaverKind.starfield
                    ? Starfield(key: ValueKey('${_s.starSpeed}/${_s.starCount}'), speed: _s.starSpeed, density: 1)
                    : Center(
                        child: Icon(
                          switch (_s.kind) {
                            SaverKind.slideshow => Icons.photo_library,
                            SaverKind.clock => Icons.schedule,
                            _ => Icons.desktop_windows,
                          },
                          color: Colors.white54,
                          size: 40,
                        ),
                      ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(children: [
          const Text('Screen saver: ', style: Xp.text),
          DropdownButton<SaverKind>(
            value: _s.kind,
            isDense: true,
            style: Xp.text,
            items: [for (final e in kSaverNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            onChanged: (v) => _set(() => _s.kind = v ?? _s.kind),
          ),
          const Spacer(),
          XpButton(
              label: 'Preview',
              onPressed: _s.kind == SaverKind.none ? null : () => _s.preview(_s.kind)),
        ]),
        const SizedBox(height: 10),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(border: Border.all(color: const Color(0xFFACA899))),
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _options()),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          _stepper('Wait:', _s.waitMinutes, 1, 120, (v) => _set(() => _s.waitMinutes = v), unit: 'minutes'),
        ]),
        const SizedBox(height: 6),
        XpCheck(
            label: 'On resume, show the Welcome screen',
            value: _s.lockOnResume,
            onChanged: (v) => _set(() => _s.lockOnResume = v)),
        const SizedBox(height: 4),
        const Text(
            "The tablet's own screen timeout (Android Settings > Display) must be longer than the wait, "
            'or the screen goes off first.',
            style: Xp.textGrey),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          XpButton(label: 'Close', isDefault: true, onPressed: () => wm.close(widget.w.id)),
        ]),
      ]),
    );
  }
}
