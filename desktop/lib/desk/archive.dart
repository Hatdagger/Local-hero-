import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'desk.dart';
import 'files.dart';
import 'window_manager.dart';
import 'xp_theme.dart';

/// Archives the file browser can unpack (7-Zip does the work on Android).
const kExtractable = {'zip', '7z', 'rar', 'tar', 'gz', 'tgz', 'bz2', 'xz', 'iso', 'cab'};

bool canExtract(String name) => kExtractable.contains(extOf(name));

/// "photos.tar.gz" -> "photos".
String archiveStem(String name) {
  var n = name;
  for (final e in const ['.tar.gz', '.tar.bz2', '.tar.xz']) {
    if (n.toLowerCase().endsWith(e)) return n.substring(0, n.length - e.length);
  }
  final dot = n.lastIndexOf('.');
  if (dot > 0) n = n.substring(0, dot);
  return n;
}

/// A folder next to the archive that doesn't exist yet: "photos", "photos (2)", ...
String defaultExtractFolder(String archivePath) {
  final base = '${parentOf(archivePath)}/${archiveStem(baseName(archivePath))}';
  if (FileSystemEntity.typeSync(base) == FileSystemEntityType.notFound) return base;
  for (var i = 2;; i++) {
    final p = '$base ($i)';
    if (FileSystemEntity.typeSync(p) == FileSystemEntityType.notFound) return p;
  }
}

class _Native {
  static const ch = MethodChannel('desk/archive');
  static void Function(int done, int total, String name)? onProgress;
  static bool _listening = false;

  static void _listen() {
    if (_listening) return;
    _listening = true;
    ch.setMethodCallHandler((call) async {
      if (call.method == 'progress') {
        final m = Map<String, dynamic>.from(call.arguments as Map);
        onProgress?.call((m['done'] as num).toInt(), (m['total'] as num).toInt(), m['name'] as String? ?? '');
      }
      return null;
    });
  }

  static Future<Map<String, dynamic>> extract(String path, String dest, String? password) async {
    _listen();
    try {
      final r = await ch.invokeMethod<Map>('extract', {'path': path, 'dest': dest, 'password': password});
      return Map<String, dynamic>.from(r ?? const {});
    } on MissingPluginException {
      return {'error': 'failed', 'message': 'Extracting needs the Android app.'};
    } catch (e) {
      return {'error': 'failed', 'message': '$e'};
    }
  }

  static Future<void> cancel() async {
    try {
      await ch.invokeMethod('cancel');
    } catch (_) {}
  }
}

/// Right-click > Extract All... (or opening an archive): pick where, then unpack.
void openExtractWindow(Desk desk, String archivePath) {
  desk.wm.open(DeskWindow(
    id: 'extract:${DateTime.now().microsecondsSinceEpoch}',
    title: 'Extract Compressed Files',
    icon: Icons.folder_zip,
    size: const Size(470, 260),
    resizable: false,
    canMaximize: false,
    content: (c, w) => _ExtractView(w: w, archive: archivePath, dest: null),
  ));
}

/// Right-click > Extract Here: straight into the archive's own folder.
void extractHere(Desk desk, String archivePath) {
  desk.wm.open(DeskWindow(
    id: 'extract:${DateTime.now().microsecondsSinceEpoch}',
    title: 'Extracting ${baseName(archivePath)}',
    icon: Icons.folder_zip,
    size: const Size(470, 260),
    resizable: false,
    canMaximize: false,
    content: (c, w) => _ExtractView(w: w, archive: archivePath, dest: parentOf(archivePath)),
  ));
}

enum _Stage { choose, working, password, error }

class _ExtractView extends StatefulWidget {
  const _ExtractView({required this.w, required this.archive, required this.dest});
  final DeskWindow w;
  final String archive;

  /// Null: ask first.
  final String? dest;

  @override
  State<_ExtractView> createState() => _ExtractViewState();
}

class _ExtractViewState extends State<_ExtractView> {
  late final _dest = TextEditingController(text: widget.dest ?? defaultExtractFolder(widget.archive));
  final _pw = TextEditingController();
  var _stage = _Stage.choose;
  bool _show = true;
  bool _wrongPw = false;
  int _done = 0;
  int _total = 0;
  String _name = '';
  String _error = '';

  @override
  void initState() {
    super.initState();
    if (widget.dest != null) {
      _show = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  @override
  void dispose() {
    if (_stage == _Stage.working) unawaited(_Native.cancel());
    _dest.dispose();
    _pw.dispose();
    super.dispose();
  }

  Future<void> _browse() async {
    try {
      final d = await FilePicker.platform.getDirectoryPath(initialDirectory: parentOf(widget.archive));
      if (d != null) setState(() => _dest.text = '$d/${archiveStem(baseName(widget.archive))}');
    } catch (_) {}
  }

  Future<void> _run() async {
    final desk = context.read<Desk>();
    final wm = context.read<WindowManager>();
    final dest = _dest.text.trim();
    if (dest.isEmpty) return;
    setState(() {
      _stage = _Stage.working;
      _done = 0;
      _total = 0;
      _name = '';
    });
    _Native.onProgress = (d, t, n) {
      if (!mounted) return;
      setState(() {
        _done = d;
        _total = t;
        if (n.isNotEmpty) _name = n;
      });
    };
    final r = await _Native.extract(widget.archive, dest, _pw.text.isEmpty ? null : _pw.text);
    _Native.onProgress = null;
    FsEvents.instance.changed();
    if (!mounted) return;
    final err = r['error'] as String?;
    if (err == null) {
      wm.close(widget.w.id);
      if (_show) desk.openExplorer(dest);
      return;
    }
    switch (err) {
      case 'cancelled':
        wm.close(widget.w.id);
      case 'password' || 'wrongPassword':
        setState(() {
          _stage = _Stage.password;
          _wrongPw = err == 'wrongPassword';
          _pw.clear();
        });
      default:
        setState(() {
          _stage = _Stage.error;
          _error = r['message'] as String? ?? 'Something went wrong.';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    final name = baseName(widget.archive);
    Widget body;
    List<Widget> buttons;
    switch (_stage) {
      case _Stage.choose:
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text("Extract '$name'.", style: Xp.textBold),
          const SizedBox(height: 10),
          const Text('Files will be extracted to this folder:', style: Xp.text),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(child: XpField(controller: _dest, onSubmitted: (_) => _run())),
            const SizedBox(width: 6),
            XpButton(label: 'Browse...', onPressed: _browse),
          ]),
          const SizedBox(height: 10),
          XpCheck(label: 'Show extracted files when finished', value: _show, onChanged: (v) => setState(() => _show = v)),
        ]);
        buttons = [
          XpButton(label: 'Extract', isDefault: true, onPressed: _run),
          XpButton(label: 'Cancel', onPressed: () => wm.close(widget.w.id)),
        ];
      case _Stage.working:
        final frac = _total <= 0 ? null : (_done / _total).clamp(0.0, 1.0);
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Extracting $name...', style: Xp.textBold),
          const SizedBox(height: 4),
          Text('To: ${_dest.text}', style: Xp.textGrey, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 12),
          Container(
            height: 18,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
            child: LinearProgressIndicator(
              value: frac,
              backgroundColor: Colors.white,
              valueColor: const AlwaysStoppedAnimation(Color(0xFF2FB52F)),
            ),
          ),
          const SizedBox(height: 6),
          Text(_name, style: Xp.text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ]);
        buttons = [XpButton(label: 'Cancel', onPressed: _Native.cancel)];
      case _Stage.password:
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.lock, color: Color(0xFFD8A31A), size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _wrongPw ? 'That password is not right. Try again:' : "'$name' is protected by a password.",
                style: Xp.textBold,
              ),
            ),
          ]),
          const SizedBox(height: 10),
          const Text('Password:', style: Xp.text),
          const SizedBox(height: 4),
          XpField(controller: _pw, obscure: true, autofocus: true, onSubmitted: (_) => _run()),
        ]);
        buttons = [
          XpButton(label: 'OK', isDefault: true, onPressed: _run),
          XpButton(label: 'Cancel', onPressed: () => wm.close(widget.w.id)),
        ];
      case _Stage.error:
        body = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.error, size: 32, color: Color(0xFFD03A1B)),
          const SizedBox(width: 12),
          Expanded(child: Text("Couldn't extract '$name'.\n\n$_error", style: Xp.text)),
        ]);
        buttons = [XpButton(label: 'OK', isDefault: true, onPressed: () => wm.close(widget.w.id))];
    }
    return Container(
      color: Xp.face,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: SingleChildScrollView(child: body)),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          for (final (i, b) in buttons.indexed) ...[if (i > 0) const SizedBox(width: 6), b],
        ]),
      ]),
    );
  }
}
