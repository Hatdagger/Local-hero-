import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/app_state.dart';
import 'window_manager.dart';
import 'xp_theme.dart';

// ======================================================================
// The one user account: name, picture, optional password, and whether the
// desktop is locked right now.

class DeskLock extends ChangeNotifier {
  DeskLock._();
  static final instance = DeskLock._();

  String name = '';
  String picture = 'builtin:0';
  String hint = '';
  bool lockAtStart = true;
  bool lockOnScreenOff = true;
  String _salt = '';
  String _hash = '';

  bool locked = false;

  /// Goes up every time the desktop locks, so the Welcome screen starts fresh
  /// (no half-typed password left over).
  int generation = 0;

  bool get hasPassword => _hash.isNotEmpty;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    name = p.getString('user.name') ?? '';
    picture = p.getString('user.picture') ?? 'builtin:0';
    hint = p.getString('user.hint') ?? '';
    lockAtStart = p.getBool('user.lockAtStart') ?? true;
    lockOnScreenOff = p.getBool('user.lockOnScreenOff') ?? true;
    _salt = p.getString('user.salt') ?? '';
    _hash = p.getString('user.hash') ?? '';
    if (picture.startsWith('/') && !File(picture).existsSync()) picture = 'builtin:0';
    locked = lockAtStart;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('user.name', name);
    await p.setString('user.picture', picture);
    await p.setString('user.hint', hint);
    await p.setBool('user.lockAtStart', lockAtStart);
    await p.setBool('user.lockOnScreenOff', lockOnScreenOff);
    await p.setString('user.salt', _salt);
    await p.setString('user.hash', _hash);
  }

  /// The name shown on the Welcome screen and the Start menu.
  String displayName(String screenName) {
    if (name.trim().isNotEmpty) return name.trim();
    return screenName.isEmpty ? 'Desktop User' : screenName;
  }

  static String hashOf(String salt, String password) =>
      sha256.convert(utf8.encode('$salt:$password')).toString();

  bool checkPassword(String password) => !hasPassword || hashOf(_salt, password) == _hash;

  /// Empty removes the password.
  Future<void> setPassword(String password, {String hint = ''}) async {
    if (password.isEmpty) {
      _salt = '';
      _hash = '';
      this.hint = '';
    } else {
      final r = Random.secure();
      _salt = base64Url.encode(List<int>.generate(16, (_) => r.nextInt(256)));
      _hash = hashOf(_salt, password);
      this.hint = hint.trim();
    }
    notifyListeners();
    await _save();
  }

  Future<void> update({String? name, String? picture, bool? lockAtStart, bool? lockOnScreenOff}) async {
    if (name != null) this.name = name.trim();
    if (picture != null) this.picture = picture;
    if (lockAtStart != null) this.lockAtStart = lockAtStart;
    if (lockOnScreenOff != null) this.lockOnScreenOff = lockOnScreenOff;
    notifyListeners();
    await _save();
  }

  void lock() {
    final wm = _wm;
    if (wm != null) {
      wm.closeStart();
      wm.closeMenu();
      wm.cancelSwitch();
    }
    locked = true;
    generation++;
    notifyListeners();
  }

  void unlock() {
    if (!locked) return;
    locked = false;
    notifyListeners();
  }

  WindowManager? _wm;
  void attach(WindowManager wm) => _wm = wm;
}

// ======================================================================
// Account pictures, drawn in code.

class _Pic {
  const _Pic(this.icon, this.top, this.bottom, this.label);
  final IconData icon;
  final Color top;
  final Color bottom;
  final String label;
}

const _pictures = <_Pic>[
  _Pic(Icons.person, Color(0xFFFFEB8A), Color(0xFFF5C518), 'Person'),
  _Pic(Icons.sports_soccer, Color(0xFF9BE07A), Color(0xFF3E9A2A), 'Football'),
  _Pic(Icons.pets, Color(0xFFFFC48A), Color(0xFFE0782A), 'Cat'),
  _Pic(Icons.local_florist, Color(0xFFFFB3D9), Color(0xFFD8458F), 'Flower'),
  _Pic(Icons.directions_car, Color(0xFFFF9C8A), Color(0xFFC8321E), 'Car'),
  _Pic(Icons.flight, Color(0xFFA8D8FF), Color(0xFF2F82D8), 'Plane'),
  _Pic(Icons.music_note, Color(0xFFD6B0FF), Color(0xFF7B3FD0), 'Music'),
  _Pic(Icons.sailing, Color(0xFF8FE3E8), Color(0xFF1E8C9E), 'Boat'),
  _Pic(Icons.sports_esports, Color(0xFFB9C2D0), Color(0xFF4C5A72), 'Games'),
  _Pic(Icons.rocket_launch, Color(0xFF8FA6FF), Color(0xFF26338F), 'Rocket'),
  _Pic(Icons.wb_sunny, Color(0xFFFFE08A), Color(0xFFF08C1C), 'Sun'),
  _Pic(Icons.forest, Color(0xFFB4E3A1), Color(0xFF2B6E36), 'Trees'),
];

/// The user's picture in a white rounded frame (yellow when [lit]).
class UserPicture extends StatelessWidget {
  const UserPicture({super.key, required this.picture, this.size = 48, this.lit = false});
  final String picture;
  final double size;
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.09);
    Widget inner;
    if (picture.startsWith('/')) {
      inner = Image.file(File(picture), fit: BoxFit.cover, width: size, height: size,
          errorBuilder: (_, __, ___) => _builtIn(0));
    } else {
      final i = int.tryParse(picture.replaceFirst('builtin:', '')) ?? 0;
      inner = _builtIn(i.clamp(0, _pictures.length - 1));
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: lit ? const Color(0xFFFFC72C) : Colors.white, width: size >= 40 ? 2.5 : 2),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 3, offset: Offset(1, 1))],
      ),
      child: ClipRRect(borderRadius: radius, child: inner),
    );
  }

  Widget _builtIn(int i) {
    final p = _pictures[i];
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.top, p.bottom],
        ),
      ),
      child: Stack(fit: StackFit.expand, children: [
        // A soft shine across the top.
        Align(
          alignment: Alignment.topCenter,
          child: FractionallySizedBox(
            heightFactor: 0.45,
            widthFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white.withValues(alpha: 0.45), Colors.white.withValues(alpha: 0)],
                ),
              ),
            ),
          ),
        ),
        Center(
          child: Icon(p.icon, size: size * 0.62, color: Colors.white, shadows: [
            Shadow(color: p.bottom.withValues(alpha: 0.9), blurRadius: 2, offset: const Offset(1, 1)),
          ]),
        ),
      ]),
    );
  }
}

// ======================================================================
// The Welcome screen.

const _bandDark = Color(0xFF00309C);
const _middle = Color(0xFF5A7EDC);
const _middleGlow = Color(0xFF8FB0F5);

/// Covers the whole desktop while it is locked.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.onTurnOff});

  /// Restart (true) or shut down (false).
  final Future<void> Function(bool restart) onTurnOff;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

enum _Phase { hidden, choosing, welcome, fading }

class _LockScreenState extends State<LockScreen> {
  final _lock = DeskLock.instance;
  final _focus = FocusNode(debugLabel: 'lock');
  final _pwFocus = FocusNode(debugLabel: 'lock password');
  final _pw = TextEditingController();
  var _phase = _Phase.hidden;
  var _gen = -1;
  bool _hover = false;
  bool _active = false; // password box showing
  bool _wrong = false;
  bool _showHint = false;
  bool _turnOff = false;

  @override
  void initState() {
    super.initState();
    _lock.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    _lock.removeListener(_changed);
    _focus.dispose();
    _pwFocus.dispose();
    _pw.dispose();
    super.dispose();
  }

  void _changed() {
    if (_lock.locked && (_phase == _Phase.hidden || _gen != _lock.generation)) {
      _gen = _lock.generation;
      _pw.clear();
      _active = false;
      _wrong = false;
      _showHint = false;
      _turnOff = false;
      _setPhase(_Phase.choosing);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    } else if (!_lock.locked && _phase == _Phase.choosing) {
      // Unlocked from elsewhere (shouldn't happen, but don't trap the user).
      _setPhase(_Phase.hidden);
    } else if (mounted) {
      setState(() {});
    }
  }

  void _setPhase(_Phase p) {
    if (mounted) {
      setState(() => _phase = p);
    } else {
      _phase = p;
    }
  }

  void _clickUser() {
    if (_phase != _Phase.choosing) return;
    if (!_lock.hasPassword) {
      _enter();
      return;
    }
    setState(() {
      _active = true;
      _wrong = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pwFocus.requestFocus();
    });
  }

  void _submit() {
    if (_lock.checkPassword(_pw.text)) {
      _enter();
    } else {
      setState(() {
        _wrong = true;
        _pw.clear();
      });
      _pwFocus.requestFocus();
    }
  }

  Future<void> _enter() async {
    setState(() {
      _phase = _Phase.welcome;
      _active = false;
      _wrong = false;
    });
    _pw.clear();
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted || _phase != _Phase.welcome) return;
    setState(() => _phase = _Phase.fading);
    _lock.unlock();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted || _phase != _Phase.fading) return;
    setState(() => _phase = _Phase.hidden);
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.handled;
    final k = e.logicalKey;
    if (_turnOff) {
      if (k == LogicalKeyboardKey.escape) setState(() => _turnOff = false);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.arrowRight) {
      _clickUser();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (_phase == _Phase.hidden) return const SizedBox.shrink();
    final app = context.watch<AppState>();
    final name = _lock.displayName(app.myScreenName);
    return AnimatedOpacity(
      opacity: _phase == _Phase.fading ? 0 : 1,
      duration: const Duration(milliseconds: 320),
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: MouseRegion(
          cursor: SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_active && !_pwFocus.hasFocus) _focus.requestFocus();
            },
            child: LayoutBuilder(builder: (context, box) {
              final band = (box.maxHeight * 0.13).clamp(56.0, 120.0);
              return Stack(children: [
                Column(children: [
                  _topBand(band),
                  Expanded(child: _middleArea(box, name)),
                  _bottomBand(band),
                ]),
                if (_turnOff) _turnOffBox(),
              ]);
            }),
          ),
        ),
      ),
    );
  }

  Widget _topBand(double h) => SizedBox(
        height: h,
        child: Column(children: [
          const Expanded(child: ColoredBox(color: _bandDark, child: SizedBox.expand())),
          Container(
            height: 2,
            decoration: const BoxDecoration(
              gradient: LinearGradient(colors: [_bandDark, Color(0xFF9FBDF8), Color(0xFFE6EEFF), Color(0xFF9FBDF8), _bandDark]),
            ),
          ),
        ]),
      );

  Widget _bottomBand(double h) => SizedBox(
        height: h,
        child: Column(children: [
          Container(
            height: 2,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                  colors: [Color(0xFF1D46B8), Color(0xFFF7A43B), Color(0xFFFFCF73), Color(0xFFF7A43B), Color(0xFF1D46B8)]),
            ),
          ),
          Expanded(
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF2453C8), Color(0xFF0E2E99)],
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Row(children: [
                if (_phase == _Phase.choosing) _TurnOffButton(onTap: () => setState(() => _turnOff = true)),
                const SizedBox(width: 20),
                if (_phase == _Phase.choosing)
                  Expanded(
                    child: Text(
                      _lock.hasPassword
                          ? 'To change your name, picture or password after you log on,\n'
                              'click your picture at the top of the Start menu.'
                          : 'You can add a password after you log on:\n'
                              'click your picture at the top of the Start menu.',
                      textAlign: TextAlign.right,
                      style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.4),
                    ),
                  ),
              ]),
            ),
          ),
        ]),
      );

  Widget _middleArea(BoxConstraints box, String name) {
    final wide = box.maxWidth >= 640;
    final welcome = _phase != _Phase.choosing;
    final left = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide ? CrossAxisAlignment.end : CrossAxisAlignment.center,
      children: welcome
          ? [
              const Text('welcome',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 54,
                    fontStyle: FontStyle.italic,
                    fontWeight: FontWeight.bold,
                    shadows: [Shadow(color: Color(0xFF1C3D9E), offset: Offset(2, 2), blurRadius: 2)],
                  )),
            ]
          : [
              const _Wordmark(),
              const SizedBox(height: 26),
              Text('To begin, click your user name',
                  textAlign: wide ? TextAlign.right : TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 17)),
            ],
    );
    final right = _UserTile(
      name: name,
      picture: _lock.picture,
      lit: _hover || _active || welcome,
      selected: _active || welcome,
      onHover: (h) => setState(() => _hover = h),
      onTap: _clickUser,
      below: welcome
          ? const Text('Loading your personal settings...', style: TextStyle(color: Colors.white, fontSize: 13))
          : _active
              ? _passwordRow()
              : null,
    );
    return Container(
      decoration: const BoxDecoration(
        color: _middle,
        gradient: RadialGradient(
          center: Alignment(-0.85, -0.95),
          radius: 1.1,
          colors: [_middleGlow, _middle],
        ),
      ),
      child: wide
          ? Row(children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Padding(padding: const EdgeInsets.only(right: 36), child: left),
                ),
              ),
              FractionallySizedBox(
                heightFactor: 0.72,
                child: Container(
                  width: 1.5,
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00FFFFFF), Color(0xDDFFFFFF), Color(0x00FFFFFF)],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(padding: const EdgeInsets.only(left: 30), child: right),
                ),
              ),
            ])
          : Center(
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  left,
                  const SizedBox(height: 30),
                  right,
                ]),
              ),
            ),
    );
  }

  Widget _passwordRow() {
    final hintText = _lock.hint.isEmpty ? 'No password hint was set.' : 'Password hint: ${_lock.hint}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      const Text('Type your password', style: TextStyle(color: Colors.white, fontSize: 13)),
      const SizedBox(height: 5),
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 190,
          height: 28,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: const Color(0xFF2A5BC9)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.centerLeft,
          child: TextField(
            controller: _pw,
            focusNode: _pwFocus,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontSize: 14, color: Colors.black),
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_wrong) setState(() => _wrong = false);
            },
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(vertical: 6),
            ),
          ),
        ),
        const SizedBox(width: 6),
        _RoundButton(
          tooltip: 'Log on',
          top: const Color(0xFF7FD36A),
          bottom: const Color(0xFF2C8E22),
          icon: Icons.arrow_forward,
          onTap: _submit,
        ),
        const SizedBox(width: 4),
        _RoundButton(
          tooltip: 'Show password hint',
          top: const Color(0xFF7DA9F6),
          bottom: const Color(0xFF2556C8),
          icon: Icons.question_mark,
          onTap: () => setState(() => _showHint = !_showHint),
        ),
      ]),
      if (_wrong || _showHint)
        Container(
          margin: const EdgeInsets.only(top: 8),
          width: 280,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFE1),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.black54),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 4, offset: Offset(2, 2))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (_wrong) ...[
              const Row(children: [
                Icon(Icons.info, size: 16, color: Color(0xFF2556C8)),
                SizedBox(width: 5),
                Text("That password didn't work", style: Xp.textBold),
              ]),
              const SizedBox(height: 3),
              const Text('Check that Caps Lock is off, then type it again.', style: Xp.text),
              const SizedBox(height: 3),
            ],
            Text(hintText, style: Xp.text),
          ]),
        ),
    ]);
  }

  Widget _turnOffBox() {
    Widget choice(String label, Color top, Color bottom, IconData icon, VoidCallback onTap) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _RoundButton(tooltip: label, top: top, bottom: bottom, icon: icon, onTap: onTap, size: 40),
            const SizedBox(height: 6),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
          ],
        );
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x66000000),
        child: Center(
          child: Container(
            width: 330,
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFF001F6E)),
              boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 10, offset: Offset(3, 3))],
            ),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                height: 48,
                color: const Color(0xFF0A2C8F),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.centerLeft,
                child: const Text('Turn off ClassicDesk',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w500)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 22),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF6D8FE6), Color(0xFF4A6FD6)],
                  ),
                ),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  choice('Turn Off', const Color(0xFFFF8F6B), const Color(0xFFC72E12), Icons.power_settings_new,
                      () => unawaited(widget.onTurnOff(false))),
                  choice('Restart', const Color(0xFF8FE07A), const Color(0xFF2F8E22), Icons.refresh,
                      () => unawaited(widget.onTurnOff(true))),
                ]),
              ),
              Container(
                height: 44,
                color: const Color(0xFF0A2C8F),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerRight,
                child: XpButton(label: 'Cancel', onPressed: () => setState(() => _turnOff = false)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Our own emblem + "ClassicDesk" lettering.
class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      // A little monitor with a sunrise on it.
      Container(
        width: 58,
        height: 46,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: const Color(0xFFEAF1FF),
          borderRadius: BorderRadius.circular(6),
          boxShadow: const [BoxShadow(color: Color(0x553A5FC8), blurRadius: 3, offset: Offset(1, 2))],
        ),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(3),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF3E86F0), Color(0xFF9CC8FF), Color(0xFF5FB843)],
              stops: [0, 0.62, 0.63],
            ),
          ),
          child: const Align(
            alignment: Alignment(0.45, 0.1),
            child: Icon(Icons.wb_sunny, size: 16, color: Color(0xFFFFD34D)),
          ),
        ),
      ),
      const SizedBox(width: 12),
      Text.rich(
        TextSpan(children: [
          const TextSpan(text: 'Classic', style: TextStyle(fontWeight: FontWeight.w400)),
          const TextSpan(text: 'Desk', style: TextStyle(fontWeight: FontWeight.w800)),
          TextSpan(
              text: ' home',
              style: TextStyle(
                  fontSize: 18, fontStyle: FontStyle.italic, color: const Color(0xFFFF9A2E).withValues(alpha: 0.95))),
        ]),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 36,
          shadows: [Shadow(color: Color(0xFF2A4FB5), offset: Offset(1, 2), blurRadius: 2)],
        ),
      ),
    ]);
  }
}

/// The user's tile: picture and name, lit up on hover.
class _UserTile extends StatelessWidget {
  const _UserTile({
    required this.name,
    required this.picture,
    required this.lit,
    required this.selected,
    required this.onHover,
    required this.onTap,
    this.below,
  });
  final String name;
  final String picture;
  final bool lit;
  final bool selected;
  final ValueChanged<bool> onHover;
  final VoidCallback onTap;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 400,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
            gradient: lit || selected
                ? const LinearGradient(colors: [Color(0xFF173FB0), Color(0xAA2D55C4), Color(0x005A7EDC)])
                : null,
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            UserPicture(picture: picture, size: 64, lit: lit),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(height: 6),
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 21,
                      shadows: [Shadow(color: Color(0xFF14348F), offset: Offset(1, 1))],
                    )),
                if (below != null) ...[const SizedBox(height: 8), below!],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton(
      {required this.tooltip,
      required this.top,
      required this.bottom,
      required this.icon,
      required this.onTap,
      this.size = 28});
  final String tooltip;
  final Color top;
  final Color bottom;
  final IconData icon;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * 0.22),
              border: Border.all(color: Colors.white, width: 1.5),
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [top, bottom]),
              boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 2, offset: Offset(1, 1))],
            ),
            child: Icon(icon, size: size * 0.62, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _TurnOffButton extends StatefulWidget {
  const _TurnOffButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_TurnOffButton> createState() => _TurnOffButtonState();
}

class _TurnOffButtonState extends State<_TurnOffButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _RoundButton(
            tooltip: 'Turn off ClassicDesk',
            top: const Color(0xFFFF8F6B),
            bottom: const Color(0xFFC72E12),
            icon: Icons.power_settings_new,
            onTap: widget.onTap,
            size: 30,
          ),
          const SizedBox(width: 9),
          Text('Turn off ClassicDesk',
              style: TextStyle(
                color: Colors.white,
                fontSize: 14,
                decoration: _hover ? TextDecoration.underline : null,
                decorationColor: Colors.white,
              )),
        ]),
      ),
    );
  }
}

// ======================================================================
// User Account window (name, picture, password, when to lock).

const kUserAccountId = 'users';

DeskWindow userAccountWindow() => DeskWindow(
      id: kUserAccountId,
      title: 'User Account',
      icon: Icons.account_circle,
      size: const Size(460, 560),
      resizable: false,
      canMaximize: false,
      content: (c, w) => _UserAccount(w: w),
    );

class _UserAccount extends StatefulWidget {
  const _UserAccount({required this.w});
  final DeskWindow w;

  @override
  State<_UserAccount> createState() => _UserAccountState();
}

class _UserAccountState extends State<_UserAccount> {
  final _lock = DeskLock.instance;
  late final _name = TextEditingController(text: _lock.name);
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  late final _hint = TextEditingController(text: _lock.hint);
  String? _msg;
  bool _msgBad = false;

  @override
  void dispose() {
    for (final c in [_name, _current, _new, _confirm, _hint]) {
      c.dispose();
    }
    super.dispose();
  }

  void _say(String m, {bool bad = false}) => setState(() {
        _msg = m;
        _msgBad = bad;
      });

  Future<void> _browse() async {
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.image);
      final path = r?.files.single.path;
      if (path == null) return;
      final dir = await getApplicationSupportDirectory();
      final ext = path.contains('.') ? path.substring(path.lastIndexOf('.')) : '.img';
      final dest = '${dir.path}/user_picture_${DateTime.now().millisecondsSinceEpoch}$ext';
      await File(path).copy(dest);
      final old = _lock.picture;
      await _lock.update(picture: dest);
      if (old.startsWith('/') && old != dest) {
        try {
          await File(old).delete();
        } catch (_) {}
      }
      if (mounted) setState(() {});
    } catch (_) {
      _say('That picture could not be opened.', bad: true);
    }
  }

  Future<void> _savePassword({required bool remove}) async {
    if (_lock.hasPassword && !_lock.checkPassword(_current.text)) {
      _say('Your current password is not right.', bad: true);
      return;
    }
    if (!remove) {
      if (_new.text.isEmpty) {
        _say('Type a new password first.', bad: true);
        return;
      }
      if (_new.text != _confirm.text) {
        _say("The new passwords don't match.", bad: true);
        return;
      }
      if (_hint.text.trim().isNotEmpty && _hint.text.trim() == _new.text) {
        _say("The hint can't be the password itself.", bad: true);
        return;
      }
    }
    await _lock.setPassword(remove ? '' : _new.text, hint: _hint.text);
    _current.clear();
    _new.clear();
    _confirm.clear();
    if (remove) _hint.clear();
    _say(remove ? 'Password removed.' : 'Password saved. You will need it on the Welcome screen.');
  }

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    final app = context.watch<AppState>();
    Widget label(String t) => Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(t, style: Xp.text));
    Widget section(String t) => Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 6),
          child: Row(children: [
            Text(t, style: Xp.textBold.copyWith(color: const Color(0xFF0A246A))),
            const SizedBox(width: 6),
            const Expanded(child: Divider(color: Color(0xFFACA899), height: 1)),
          ]),
        );

    return ListenableBuilder(
      listenable: _lock,
      builder: (context, _) => Container(
        color: Xp.face,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  UserPicture(picture: _lock.picture, size: 64),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      label('Name on the Welcome screen:'),
                      XpField(
                        controller: _name,
                        hint: _lock.displayName(app.myScreenName),
                        onSubmitted: (v) => _lock.update(name: v),
                        onChanged: (v) => _lock.update(name: v),
                      ),
                    ]),
                  ),
                ]),
                section('Picture'),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (var i = 0; i < _pictures.length; i++)
                    Tooltip(
                      message: _pictures[i].label,
                      child: GestureDetector(
                        onTap: () => _lock.update(picture: 'builtin:$i'),
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            border: Border.all(
                                color: _lock.picture == 'builtin:$i' ? Xp.selection : Colors.transparent, width: 2),
                          ),
                          child: UserPicture(picture: 'builtin:$i', size: 40),
                        ),
                      ),
                    ),
                ]),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: XpButton(label: 'Browse for a Picture...', onPressed: _browse),
                ),
                section('Password'),
                Text(
                  _lock.hasPassword
                      ? 'Your account has a password.'
                      : 'No password: clicking your name on the Welcome screen goes straight to the desktop.',
                  style: Xp.text,
                ),
                const SizedBox(height: 6),
                if (_lock.hasPassword) ...[
                  label('Current password:'),
                  XpField(controller: _current, obscure: true),
                  const SizedBox(height: 6),
                ],
                label(_lock.hasPassword ? 'New password:' : 'Password:'),
                XpField(controller: _new, obscure: true),
                const SizedBox(height: 6),
                label('Type it again to confirm:'),
                XpField(controller: _confirm, obscure: true),
                const SizedBox(height: 6),
                label('Password hint (anyone at the Welcome screen can see it):'),
                XpField(controller: _hint),
                const SizedBox(height: 8),
                Row(children: [
                  XpButton(
                      label: _lock.hasPassword ? 'Change Password' : 'Create Password',
                      onPressed: () => _savePassword(remove: false)),
                  const SizedBox(width: 6),
                  if (_lock.hasPassword)
                    XpButton(label: 'Remove Password', onPressed: () => _savePassword(remove: true)),
                ]),
                if (_msg != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(_msg!,
                        style: Xp.text.copyWith(color: _msgBad ? const Color(0xFFC00000) : const Color(0xFF1E6B1E))),
                  ),
                section('Welcome screen'),
                XpCheck(
                  label: 'Show the Welcome screen when ClassicDesk starts',
                  value: _lock.lockAtStart,
                  onChanged: (v) => _lock.update(lockAtStart: v),
                ),
                const SizedBox(height: 4),
                XpCheck(
                  label: 'Show it when the screen turns off',
                  value: _lock.lockOnScreenOff,
                  onChanged: (v) => _lock.update(lockOnScreenOff: v),
                ),
                const SizedBox(height: 4),
                const Text('You can also lock any time with Windows key + L.', style: Xp.textGrey),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            XpButton(
                label: 'Lock Now',
                onPressed: () {
                  wm.close(widget.w.id);
                  _lock.lock();
                }),
            const SizedBox(width: 6),
            XpButton(label: 'Close', isDefault: true, onPressed: () => wm.close(widget.w.id)),
          ]),
        ]),
      ),
    );
  }
}
