import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'claude_window.dart';
import 'desk.dart';
import 'desktop_icons.dart' show XpPopupItem, xpPopup;
import 'web_menu.dart';
import 'window_manager.dart';
import 'xp_theme.dart';

/// Claude, dressed up as AIM: projects are buddy groups, chats are buddies
/// (newest at the top), and a chat opens as an Instant Message window.
///
/// Talking to claude.ai goes through a small hidden web page on claude.ai,
/// so it uses the sign-in from the Claude web window. These are the same
/// calls the site itself makes; they are not an official interface and may
/// change, so every chat window can also be shown as the real web page.

const kClaudeBuddyListId = kClaudeId;
String claudeImId(String uuid) => 'claude:im:$uuid';

// ======================================================================
// Data

class ClaudeChat {
  ClaudeChat({required this.uuid, required this.name, required this.updated, this.project, this.starred = false, this.model});
  final String uuid;
  String name;
  DateTime updated;
  String? project;
  bool starred;

  /// The model claude.ai says this chat uses (may be unknown).
  String? model;

  String get title => name.trim().isEmpty ? 'Untitled chat' : name;
}

class ClaudeProject {
  ClaudeProject(this.uuid, this.name);
  final String uuid;
  final String name;
}

class ClaudeLine {
  ClaudeLine({required this.mine, required this.text, this.uuid, this.tag});
  final bool mine;
  String text;
  final String? uuid;

  /// Claude's screen name for this reply, e.g. "Claude (Opus 5.5 · High)".
  String? tag;
}

// ----------------------------------------------------------------------
// Models and effort

class ClaudeModelChoice {
  const ClaudeModelChoice(this.id, this.label);
  final String id; // '' = whatever claude.ai picks
  final String label;
}

const kClaudeModels = [
  ClaudeModelChoice('', 'Default'),
  ClaudeModelChoice('claude-opus-5-5', 'Opus 5.5'),
  ClaudeModelChoice('claude-sonnet-5-5', 'Sonnet 5.5'),
  ClaudeModelChoice('claude-haiku-5-5', 'Haiku 5.5'),
  ClaudeModelChoice('claude-fable-5-2', 'Fable 5.2'),
];

const kClaudeEfforts = ['', 'low', 'medium', 'high'];

/// "claude-sonnet-4-6" -> "Sonnet 4.6".
String claudeModelLabel(String? id) {
  if (id == null || id.isEmpty) return 'Default';
  for (final m in kClaudeModels) {
    if (m.id == id) return m.label;
  }
  final parts = id.replaceFirst('claude-', '').split('-').where((p) => p.isNotEmpty && p.length < 8).toList();
  final words = parts.where((p) => int.tryParse(p) == null).toList();
  final nums = parts.where((p) => int.tryParse(p) != null).toList();
  if (words.isEmpty) return id;
  final name = words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
  return nums.isEmpty ? name : '$name ${nums.join('.')}';
}

String claudeEffortLabel(String? e) =>
    (e == null || e.isEmpty) ? 'Default' : e[0].toUpperCase() + e.substring(1);

/// Claude's screen name in an IM window.
String claudeTag(String? model, String? effort) {
  final parts = <String>[
    if (model != null && model.isNotEmpty) claudeModelLabel(model),
    if (effort != null && effort.isNotEmpty) claudeEffortLabel(effort),
  ];
  return parts.isEmpty ? 'Claude' : 'Claude (${parts.join(' \u00b7 ')})';
}

enum ClaudeLink { starting, ready, signedOut, failed }

class ClaudeApi extends ChangeNotifier {
  ClaudeApi._() {
    _load();
  }
  static final instance = ClaudeApi._();

  WebViewController? _c;
  final _ready = Completer<void>();
  int _next = 1;
  final Map<int, Completer<(int, String)>> _calls = {};
  final Map<int, void Function(String? delta, bool done, String? error)> _streams = {};

  ClaudeLink link = ClaudeLink.starting;
  String? error;
  String? org;
  List<ClaudeChat> chats = [];
  List<ClaudeProject> projects = [];
  Set<String> archived = {};
  bool loading = false;

  /// Model / effort picked for new chats, and per chat.
  String defaultModel = '';
  String defaultEffort = '';
  Map<String, String> chatModel = {};
  Map<String, String> chatEffort = {};

  /// Screen names of replies sent from here (message uuid -> tag).
  Map<String, String> lineTags = {};

  /// Buddy-list group order the user dragged into place.
  List<String> groupOrder = [];

  static Map<String, String> _map(String? raw) {
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, '$v'));
    } catch (_) {
      return {};
    }
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    archived = (p.getStringList('claude.archived') ?? []).toSet();
    groupOrder = p.getStringList('claude.groupOrder') ?? [];
    defaultModel = p.getString('claude.model') ?? '';
    defaultEffort = p.getString('claude.effort') ?? '';
    chatModel = _map(p.getString('claude.chatModel'));
    chatEffort = _map(p.getString('claude.chatEffort'));
    lineTags = _map(p.getString('claude.lineTags'));
    notifyListeners();
  }

  Future<void> _saveChoices() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('claude.model', defaultModel);
    await p.setString('claude.effort', defaultEffort);
    await p.setString('claude.chatModel', jsonEncode(chatModel));
    await p.setString('claude.chatEffort', jsonEncode(chatEffort));
  }

  String modelFor(String uuid) => chatModel[uuid] ?? defaultModel;
  String effortFor(String uuid) => chatEffort[uuid] ?? defaultEffort;

  /// Also becomes the choice for new chats.
  void setModel(String uuid, String model) {
    chatModel[uuid] = model;
    defaultModel = model;
    unawaited(_saveChoices());
    notifyListeners();
  }

  void setEffort(String uuid, String effort) {
    chatEffort[uuid] = effort;
    defaultEffort = effort;
    unawaited(_saveChoices());
    notifyListeners();
  }

  void tagLine(String messageUuid, String tag) {
    lineTags[messageUuid] = tag;
    if (lineTags.length > 2000) lineTags.remove(lineTags.keys.first);
    unawaited(SharedPreferences.getInstance().then((p) => p.setString('claude.lineTags', jsonEncode(lineTags))));
  }

  void setGroupOrder(List<String> order) {
    groupOrder = [...order];
    unawaited(SharedPreferences.getInstance().then((p) => p.setStringList('claude.groupOrder', groupOrder)));
    notifyListeners();
  }

  Future<void> _saveArchived() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList('claude.archived', archived.toList());
  }

  /// The hidden page. The buddy list keeps it in the window tree (1 pixel).
  WebViewController get controller {
    final existing = _c;
    if (existing != null) return existing;
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(kClaudeDesktopUa)
      ..addJavaScriptChannel('DeskApi', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(onPageFinished: (_) async {
        try {
          await _c!.runJavaScript(_bridgeJs);
        } catch (_) {}
        if (!_ready.isCompleted) _ready.complete();
      }))
      ..loadRequest(Uri.parse('https://claude.ai/robots.txt'));
    _c = c;
    return c;
  }

  void _onMessage(String raw) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final id = (j['id'] as num?)?.toInt() ?? 0;
    if (j['stream'] == true) {
      final f = _streams[id];
      if (f == null) return;
      final done = j['done'] == true;
      f(j['delta'] as String?, done, j['error'] as String?);
      if (done) _streams.remove(id);
      return;
    }
    _calls.remove(id)?.complete(((j['status'] as num?)?.toInt() ?? 0, j['body'] as String? ?? ''));
  }

  Future<(int, String)> _raw(String method, String path, [Object? body]) async {
    controller;
    await _ready.future.timeout(const Duration(seconds: 30));
    final id = _next++;
    final done = Completer<(int, String)>();
    _calls[id] = done;
    final b = body == null ? 'null' : jsonEncode(jsonEncode(body));
    await _c!.runJavaScript('window.__deskCall($id, ${jsonEncode(method)}, ${jsonEncode(path)}, $b)');
    return done.future.timeout(const Duration(seconds: 45), onTimeout: () {
      _calls.remove(id);
      return (0, 'timed out');
    });
  }

  Future<dynamic> _json(String method, String path, [Object? body]) async {
    final (status, text) = await _raw(method, path, body);
    if (status == 401 || status == 403) {
      link = ClaudeLink.signedOut;
      notifyListeners();
      throw const ClaudeSignedOut();
    }
    if (status < 200 || status >= 300) throw Exception('claude.ai said $status');
    if (text.isEmpty) return null;
    return jsonDecode(text);
  }

  String get _o => '/api/organizations/$org';

  Future<void> refresh() async {
    if (loading) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      if (org == null) {
        final orgs = (await _json('GET', '/api/organizations')) as List<dynamic>;
        if (orgs.isEmpty) throw Exception('No Claude account found');
        Map<String, dynamic> pick = orgs.first as Map<String, dynamic>;
        for (final o in orgs) {
          final caps = (o as Map<String, dynamic>)['capabilities'];
          if (caps is List && caps.contains('chat')) {
            pick = o;
            break;
          }
        }
        org = pick['uuid'] as String;
      }
      final cs = (await _json('GET', '$_o/chat_conversations?limit=500')) as List<dynamic>;
      List<dynamic> ps = const [];
      try {
        ps = (await _json('GET', '$_o/projects')) as List<dynamic>;
      } catch (e) {
        if (e is ClaudeSignedOut) rethrow;
      }
      projects = [
        for (final p in ps.cast<Map<String, dynamic>>())
          if (p['archived_at'] == null) ClaudeProject(p['uuid'] as String, (p['name'] as String?) ?? 'Project'),
      ];
      chats = [
        for (final c in cs.cast<Map<String, dynamic>>())
          ClaudeChat(
            uuid: c['uuid'] as String,
            name: (c['name'] as String?) ?? '',
            updated: DateTime.tryParse((c['updated_at'] as String?) ?? '') ?? DateTime(2000),
            project: (c['project_uuid'] as String?) ?? ((c['project'] as Map<String, dynamic>?)?['uuid'] as String?),
            starred: c['is_starred'] == true,
            model: c['model'] as String?,
          ),
      ]..sort((a, b) => b.updated.compareTo(a.updated));
      link = ClaudeLink.ready;
    } on ClaudeSignedOut {
      link = ClaudeLink.signedOut;
    } catch (e) {
      link = ClaudeLink.failed;
      error = '$e'.replaceFirst('Exception: ', '');
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  ClaudeChat? chat(String uuid) {
    for (final c in chats) {
      if (c.uuid == uuid) return c;
    }
    return null;
  }

  void _touch(String uuid) {
    final c = chat(uuid);
    if (c == null) return;
    c.updated = DateTime.now();
    chats.sort((a, b) => b.updated.compareTo(a.updated));
    notifyListeners();
  }

  Future<ClaudeChat> newChat({String? project}) async {
    if (org == null) await refresh();
    final uuid = _uuid4();
    await _json('POST', '$_o/chat_conversations', {
      'uuid': uuid,
      'name': '',
      if (project != null) 'project_uuid': project,
    });
    final c = ClaudeChat(uuid: uuid, name: '', updated: DateTime.now(), project: project);
    chats.insert(0, c);
    notifyListeners();
    return c;
  }

  Future<void> rename(String uuid, String name) async {
    await _json('PUT', '$_o/chat_conversations/$uuid', {'name': name});
    chat(uuid)?.name = name;
    notifyListeners();
  }

  Future<void> setStarred(String uuid, bool on) async {
    await _json('PUT', '$_o/chat_conversations/$uuid', {'is_starred': on});
    chat(uuid)?.starred = on;
    notifyListeners();
  }

  Future<void> delete(String uuid) async {
    await _json('DELETE', '$_o/chat_conversations/$uuid');
    chats.removeWhere((c) => c.uuid == uuid);
    archived.remove(uuid);
    unawaited(_saveArchived());
    notifyListeners();
  }

  void setArchived(String uuid, bool on) => setArchivedMany([uuid], on);

  void setArchivedMany(Iterable<String> uuids, bool on) {
    for (final u in uuids) {
      on ? archived.add(u) : archived.remove(u);
    }
    unawaited(_saveArchived());
    notifyListeners();
  }

  /// The chat's messages along its current branch, oldest first.
  Future<(List<ClaudeLine>, String?, String)> messages(String uuid) async {
    if (org == null) await refresh();
    final j = (await _json('GET', '$_o/chat_conversations/$uuid?tree=False&rendering_mode=messages&render_all_tools=true'))
        as Map<String, dynamic>;
    final out = <ClaudeLine>[];
    final msgs = (j['chat_messages'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>().toList()
      ..sort((a, b) => ((a['index'] as num?) ?? 0).compareTo((b['index'] as num?) ?? 0));
    for (final m in msgs) {
      final parts = <String>[];
      final content = m['content'];
      if (content is List) {
        for (final p in content) {
          if (p is Map && p['type'] == 'text' && p['text'] is String) parts.add(p['text'] as String);
        }
      }
      var text = parts.join('\n\n');
      if (text.isEmpty) text = (m['text'] as String?) ?? '';
      final files = (m['attachments'] as List?)?.length ?? 0;
      if (files > 0) text = '$text\n[$files attachment${files == 1 ? '' : 's'}]'.trim();
      final mid = m['uuid'] as String?;
      final mine = m['sender'] == 'human';
      String? tag;
      if (!mine) {
        tag = (mid == null ? null : lineTags[mid]) ??
            ((m['model'] is String) ? claudeTag(m['model'] as String, null) : null) ??
            ((j['model'] is String) ? claudeTag(j['model'] as String, null) : null);
      }
      out.add(ClaudeLine(mine: mine, text: text, uuid: mid, tag: tag));
    }
    final leaf = (j['current_leaf_message_uuid'] as String?) ?? (msgs.isEmpty ? null : msgs.last['uuid'] as String?);
    final name = (j['name'] as String?) ?? '';
    final c = chat(uuid);
    if (c != null && name.isNotEmpty) c.name = name;
    if (c != null && j['model'] is String) c.model = j['model'] as String;
    return (out, leaf, name);
  }

  /// Sends [text] with the chosen [model] and [effort] ('' = default) and
  /// streams the reply. If claude.ai turns down the effort or model setting,
  /// it is sent again without it. Returns which settings were actually sent.
  Future<({bool modelSent, bool effortSent})> send(
      String uuid, String text, String? parent, String model, String effort, void Function(String delta) onDelta) async {
    var useModel = model.isNotEmpty;
    var useEffort = effort.isNotEmpty;
    while (true) {
      var gotText = false;
      try {
        await _stream(uuid, {
          'prompt': text,
          'parent_message_uuid': parent ?? '00000000-0000-4000-8000-000000000000',
          'timezone': DateTime.now().timeZoneName,
          'attachments': [],
          'files': [],
          'rendering_mode': 'messages',
          if (useModel) 'model': model,
          if (useEffort) 'effort': effort,
        }, (d) {
          gotText = true;
          onDelta(d);
        });
        _touch(uuid);
        return (modelSent: useModel, effortSent: useEffort);
      } catch (e) {
        final msg = '$e'.replaceFirst('Exception: ', '');
        final turnedDown = !gotText && RegExp(r'^4(00|04|09|22)\b').hasMatch(msg);
        if (turnedDown && useEffort) {
          useEffort = false;
          continue;
        }
        if (turnedDown && useModel) {
          useModel = false;
          continue;
        }
        rethrow;
      }
    }
  }

  Future<void> _stream(String uuid, Map<String, dynamic> request, void Function(String delta) onDelta) async {
    controller;
    await _ready.future;
    final id = _next++;
    final done = Completer<void>();
    _streams[id] = (delta, isDone, err) {
      if (delta != null && delta.isNotEmpty) onDelta(delta);
      if (isDone && !done.isCompleted) {
        if (err != null) {
          if (err.startsWith('401') || err.startsWith('403')) {
            link = ClaudeLink.signedOut;
            notifyListeners();
          }
          done.completeError(Exception(err));
        } else {
          done.complete();
        }
      }
    };
    final body = jsonEncode(jsonEncode(request));
    await _c!.runJavaScript(
        'window.__deskStream($id, ${jsonEncode('$_o/chat_conversations/$uuid/completion')}, $body)');
    return done.future;
  }

  static String _uuid4() {
    final r = math.Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }
}

class ClaudeSignedOut implements Exception {
  const ClaudeSignedOut();
}

const _bridgeJs = r'''
(function () {
  if (window.__deskCall) return;
  function post(o) { try { DeskApi.postMessage(JSON.stringify(o)); } catch (e) {} }
  window.__deskCall = function (id, method, path, body) {
    var opt = { method: method, credentials: 'include', headers: { 'Content-Type': 'application/json' } };
    if (body !== null && body !== undefined) opt.body = body;
    fetch(path, opt).then(function (r) {
      return r.text().then(function (t) { post({ id: id, status: r.status, body: t }); });
    }).catch(function (e) { post({ id: id, status: 0, body: String(e) }); });
  };
  window.__deskStream = function (id, path, body) {
    fetch(path, {
      method: 'POST', credentials: 'include',
      headers: { 'Content-Type': 'application/json', 'Accept': 'text/event-stream' }, body: body
    }).then(function (r) {
      if (!r.ok) {
        return r.text().then(function (t) {
          post({ id: id, stream: true, done: true, error: r.status + ' ' + t.slice(0, 200) });
        });
      }
      var reader = r.body.getReader(), dec = new TextDecoder(), buf = '';
      function pump() {
        return reader.read().then(function (res) {
          if (res.done) { post({ id: id, stream: true, done: true }); return; }
          buf += dec.decode(res.value, { stream: true });
          var lines = buf.split('\n');
          buf = lines.pop();
          var out = '';
          for (var i = 0; i < lines.length; i++) {
            var l = lines[i];
            if (l.indexOf('data:') !== 0) continue;
            var d = l.slice(5).trim();
            if (!d || d === '[DONE]') continue;
            try {
              var j = JSON.parse(d);
              if (typeof j.completion === 'string') out += j.completion;
              else if (j.type === 'content_block_delta' && j.delta && typeof j.delta.text === 'string') out += j.delta.text;
              else if (j.type === 'error' && j.error) {
                post({ id: id, stream: true, done: true, error: (j.error.message || 'error') });
                return;
              }
            } catch (e) {}
          }
          if (out) post({ id: id, stream: true, delta: out });
          return pump();
        });
      }
      return pump();
    }).catch(function (e) { post({ id: id, stream: true, done: true, error: String(e) }); });
  };
})();
''';

// ======================================================================
// Shared actions (buddy list and IM windows)

Future<String?> _ask(BuildContext context, String title, String label, String initial) {
  final ctl = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: Xp.face,
      shape: const RoundedRectangleBorder(),
      title: Text(title, style: Xp.textBold),
      content: SizedBox(
        width: 320,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Xp.text),
          const SizedBox(height: 6),
          TextField(
            controller: ctl,
            autofocus: true,
            style: Xp.text,
            onSubmitted: (v) => Navigator.pop(c, v),
            decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
          ),
        ]),
      ),
      actions: [
        XpButton(label: 'OK', isDefault: true, onPressed: () => Navigator.pop(c, ctl.text)),
        XpButton(label: 'Cancel', onPressed: () => Navigator.pop(c)),
      ],
    ),
  );
}

Future<bool> _confirm(BuildContext context, String title, String text) async {
  final v = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: Xp.face,
      shape: const RoundedRectangleBorder(),
      title: Text(title, style: Xp.textBold),
      content: Row(children: [
        const Icon(Icons.warning_amber, color: Color(0xFFE0A000), size: 32),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: Xp.text)),
      ]),
      actions: [
        XpButton(label: 'Yes', isDefault: true, onPressed: () => Navigator.pop(c, true)),
        XpButton(label: 'No', onPressed: () => Navigator.pop(c, false)),
      ],
    ),
  );
  return v ?? false;
}

void _fail(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Claude: ${'$e'.replaceFirst('Exception: ', '')}')));
}

Future<void> renameChat(BuildContext context, ClaudeChat c) async {
  final name = await _ask(context, 'Rename Chat', 'New name for this chat:', c.name);
  if (name == null || name.trim().isEmpty || !context.mounted) return;
  try {
    await ClaudeApi.instance.rename(c.uuid, name.trim());
    if (context.mounted) context.read<WindowManager>().setTitle(claudeImId(c.uuid), '${name.trim()} - Instant Message');
  } catch (e) {
    if (context.mounted) _fail(context, e);
  }
}

Future<void> deleteChat(BuildContext context, ClaudeChat c) async {
  final ok = await _confirm(context, 'Delete Chat', 'Delete "${c.title}" from your Claude account? This cannot be undone.');
  if (!ok || !context.mounted) return;
  final wm = context.read<WindowManager>();
  try {
    await ClaudeApi.instance.delete(c.uuid);
    wm.close(claudeImId(c.uuid));
  } catch (e) {
    if (context.mounted) _fail(context, e);
  }
}

Future<void> deleteChats(BuildContext context, List<ClaudeChat> cs) async {
  if (cs.length == 1) return deleteChat(context, cs.first);
  final ok = await _confirm(context, 'Delete Chats', 'Delete these ${cs.length} chats from your Claude account? This cannot be undone.');
  if (!ok || !context.mounted) return;
  final wm = context.read<WindowManager>();
  for (final c in cs) {
    try {
      await ClaudeApi.instance.delete(c.uuid);
      wm.close(claudeImId(c.uuid));
    } catch (e) {
      if (context.mounted) _fail(context, e);
      return;
    }
  }
}

Future<void> starChats(BuildContext context, List<ClaudeChat> cs, bool on) async {
  for (final c in cs) {
    if (c.starred == on) continue;
    try {
      await ClaudeApi.instance.setStarred(c.uuid, on);
    } catch (e) {
      if (context.mounted) _fail(context, e);
      return;
    }
  }
}

Future<void> toggleStar(BuildContext context, ClaudeChat c) async {
  try {
    await ClaudeApi.instance.setStarred(c.uuid, !c.starred);
  } catch (e) {
    if (context.mounted) _fail(context, e);
  }
}

void openClaudeIm(WindowManager wm, ClaudeChat c) => wm.open(claudeImWindow(c.uuid, c.title));

Future<void> newClaudeChat(BuildContext context, {String? project}) async {
  final wm = context.read<WindowManager>();
  try {
    final c = await ClaudeApi.instance.newChat(project: project);
    openClaudeIm(wm, c);
  } catch (e) {
    if (context.mounted) _fail(context, e);
  }
}

List<XpPopupItem> chatMenuItems(BuildContext context, ClaudeChat c, {bool fromList = true}) {
  final api = ClaudeApi.instance;
  final wm = context.read<WindowManager>();
  final isArchived = api.archived.contains(c.uuid);
  return [
    if (fromList) XpPopupItem('Send Instant Message', () => openClaudeIm(wm, c), bold: true),
    XpPopupItem('Open as Web Page', () => wm.open(claudeWebWindow(path: '/chat/${c.uuid}'))),
    XpPopupItem('Copy Link', () => Clipboard.setData(ClipboardData(text: 'https://claude.ai/chat/${c.uuid}'))),
    const XpPopupItem.sep(),
    XpPopupItem('Rename...', () => renameChat(context, c)),
    XpPopupItem(c.starred ? 'Remove Star' : 'Star (move to Starred)', () => toggleStar(context, c)),
    XpPopupItem(isArchived ? 'Unarchive' : 'Archive (hide in Archived group)', () => api.setArchived(c.uuid, !isArchived)),
    const XpPopupItem.sep(),
    XpPopupItem('Delete Chat...', () => deleteChat(context, c)),
  ];
}

// ======================================================================
// Buddy list

DeskWindow claudeBuddyListWindow() => DeskWindow(
      id: kClaudeBuddyListId,
      title: 'Claude Buddy List',
      icon: Icons.auto_awesome,
      size: const Size(270, 580),
      minSize: const Size(200, 300),
      dockable: true,
      content: (c, w) => _ClaudeBuddyList(w: w),
    );

class _ClaudeBuddyList extends StatefulWidget {
  const _ClaudeBuddyList({required this.w});
  final DeskWindow w;

  @override
  State<_ClaudeBuddyList> createState() => _ClaudeBuddyListState();
}

class _Group {
  _Group(this.id, this.label, this.list, {this.project, this.dim = false, this.always = false});
  final String id;
  final String label;
  final List<ClaudeChat> list;
  final String? project;
  final bool dim;
  final bool always;
  bool get shown => always || list.isNotEmpty;
}

/// One line of the buddy list: a group header, or a chat inside a group.
class _Row {
  _Row.group(this.g) : chat = null;
  _Row.chat(this.g, this.chat);
  final _Group g;
  final ClaudeChat? chat;
  String get key => chat == null ? 'g:${g.id}' : 'c:${chat!.uuid}';
}

class _ClaudeBuddyListState extends State<_ClaudeBuddyList> {
  final api = ClaudeApi.instance;
  String? _sel; // focused row key: 'g:<group>' or 'c:<chat uuid>'
  String? _anchor; // where a Shift selection starts
  Set<String> _picked = {}; // selected chats (uuids), for doing several at once
  int _lastSelIndex = 0;
  final Set<String> _collapsed = {'__archived__'};
  Timer? _poll;
  final _listFocus = FocusNode(debugLabel: 'Claude buddy list');
  final _selRowKey = GlobalKey();
  String? _dropTarget;

  // Rebuilt on every build; keyboard handling walks these.
  List<_Row> _rows = [];
  List<_Group> _groups = [];

  @override
  void initState() {
    super.initState();
    api.addListener(_repaint);
    unawaited(api.refresh());
    // New chats made elsewhere (phone, web) show up on their own.
    _poll = Timer.periodic(const Duration(minutes: 1), (_) => api.refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    api.removeListener(_repaint);
    _listFocus.dispose();
    super.dispose();
  }

  void _repaint() {
    if (mounted) setState(() {});
  }

  ClaudeChat? get _selectedChat => (_sel != null && _sel!.startsWith('c:')) ? api.chat(_sel!.substring(2)) : null;

  List<ClaudeChat> get _pickedChats => [
        for (final r in _rows)
          if (r.chat != null && _picked.contains(r.chat!.uuid)) r.chat!,
      ];

  // ---------------------------------------------------------------- groups

  List<_Group> _buildGroups() {
    final live = api.chats.where((c) => !api.archived.contains(c.uuid)).toList();
    final def = <_Group>[_Group('__starred__', 'Starred', live.where((c) => c.starred).toList())];
    // Projects, the one with the newest chat first.
    final byProject = <String, List<ClaudeChat>>{};
    for (final c in live) {
      if (c.project != null && !c.starred) byProject.putIfAbsent(c.project!, () => []).add(c);
    }
    final projs = [...api.projects];
    DateTime newest(ClaudeProject p) => byProject[p.uuid]?.first.updated ?? DateTime(1990);
    projs.sort((a, b) => newest(b).compareTo(newest(a)));
    for (final p in projs) {
      def.add(_Group('p:${p.uuid}', p.name, byProject[p.uuid] ?? const [], project: p.uuid, always: true));
    }
    final known = api.projects.map((p) => p.uuid).toSet();
    def.add(_Group('__chats__', 'Chats',
        live.where((c) => !c.starred && (c.project == null || !known.contains(c.project))).toList(),
        always: true));
    def.add(_Group('__archived__', 'Archived', api.chats.where((c) => api.archived.contains(c.uuid)).toList(), dim: true));

    // Apply the order the user dragged groups into. Groups that are new since
    // then keep their usual spot.
    final saved = api.groupOrder;
    if (saved.isEmpty) return def;
    final byId = {for (final g in def) g.id: g};
    final out = <_Group>[for (final id in saved) if (byId.containsKey(id)) byId[id]!];
    for (var i = 0; i < def.length; i++) {
      if (!out.contains(def[i])) out.insert(math.min(i, out.length), def[i]);
    }
    return out;
  }

  /// Puts group [id] where [target] is (after it when moving down, before it
  /// when moving up), and remembers the order.
  void _moveGroup(String id, String target) {
    if (id == target) return;
    final order = _groups.map((g) => g.id).toList();
    final from = order.indexOf(id);
    final to = order.indexOf(target);
    if (from < 0 || to < 0) return;
    order.removeAt(from);
    final t = order.indexOf(target);
    order.insert(from < to ? t + 1 : t, id);
    api.setGroupOrder(order);
  }

  void _moveGroupStep(String id, int dir) {
    final shown = _groups.where((g) => g.shown).toList();
    final i = shown.indexWhere((g) => g.id == id);
    final j = i + dir;
    if (i < 0 || j < 0 || j >= shown.length) return;
    _moveGroup(id, shown[j].id);
    _reveal(dir > 0);
  }

  void _toggle(String id) => setState(() => _collapsed.contains(id) ? _collapsed.remove(id) : _collapsed.add(id));

  // ---------------------------------------------------------------- keyboard

  /// Moves the focus to [key]. [extend] (Shift) selects every chat from the
  /// anchor to here; [toggle] (Ctrl) adds or removes just this chat; otherwise
  /// only this row is selected.
  void _select(String key, {bool down = true, bool extend = false, bool toggle = false}) {
    setState(() {
      final uuid = key.startsWith('c:') ? key.substring(2) : null;
      if (extend && _anchor != null) {
        final a = _rows.indexWhere((r) => r.key == _anchor);
        final b = _rows.indexWhere((r) => r.key == key);
        if (a >= 0 && b >= 0) {
          _picked = {
            for (var i = math.min(a, b); i <= math.max(a, b); i++)
              if (_rows[i].chat != null) _rows[i].chat!.uuid,
          };
        }
      } else if (toggle) {
        if (uuid != null) _picked.contains(uuid) ? _picked.remove(uuid) : _picked.add(uuid);
        _anchor = key;
      } else {
        _anchor = key;
        _picked = {if (uuid != null) uuid};
      }
      _sel = key;
    });
    _reveal(down);
  }

  void _click(String key) {
    _listFocus.requestFocus();
    final hw = HardwareKeyboard.instance;
    _select(key, extend: hw.isShiftPressed, toggle: hw.isControlPressed && !hw.isShiftPressed);
  }

  List<XpPopupItem> _bulkMenu(List<ClaudeChat> cs) {
    final wm = context.read<WindowManager>();
    final ids = cs.map((c) => c.uuid).toList();
    final n = cs.length;
    final anyLive = cs.any((c) => !api.archived.contains(c.uuid));
    final anyArchived = cs.any((c) => api.archived.contains(c.uuid));
    return [
      if (anyLive) XpPopupItem('Archive $n Chats', () => api.setArchivedMany(ids, true), bold: true),
      if (anyArchived) XpPopupItem('Unarchive $n Chats', () => api.setArchivedMany(ids, false), bold: !anyLive),
      XpPopupItem('Open $n Instant Messages', () {
        for (final c in cs) {
          openClaudeIm(wm, c);
        }
      }),
      const XpPopupItem.sep(),
      if (cs.any((c) => !c.starred)) XpPopupItem('Star All', () => starChats(context, cs, true)),
      if (cs.any((c) => c.starred)) XpPopupItem('Remove Stars', () => starChats(context, cs, false)),
      const XpPopupItem.sep(),
      XpPopupItem('Delete $n Chats...', () => deleteChats(context, cs)),
    ];
  }

  void _chatMenu(ClaudeChat c, Offset at) {
    final picked = _pickedChats;
    if (picked.length > 1 && _picked.contains(c.uuid)) {
      xpPopup(context, at, _bulkMenu(picked));
    } else {
      xpPopup(context, at, chatMenuItems(context, c));
    }
  }

  void _reveal(bool down) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _selRowKey.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(ctx,
          alignmentPolicy:
              down ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd : ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  void _menuForSelected() {
    final ctx = _selRowKey.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final at = box.localToGlobal(Offset(24, box.size.height));
    final row = _rows.firstWhere((r) => r.key == _sel, orElse: () => _rows.first);
    if (row.chat != null) {
      _chatMenu(row.chat!, at);
    } else {
      xpPopup(context, at, _groupMenu(row.g));
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (_rows.isEmpty) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final hw = HardwareKeyboard.instance;
    var i = _rows.indexWhere((r) => r.key == _sel);
    final row = i < 0 ? null : _rows[i];

    if (hw.isAltPressed || hw.isMetaPressed) return KeyEventResult.ignored;

    // Ctrl+Up / Ctrl+Down move the selected group.
    if (hw.isControlPressed && (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown)) {
      if (row != null) _moveGroupStep(row.g.id, k == LogicalKeyboardKey.arrowDown ? 1 : -1);
      return KeyEventResult.handled;
    }
    // Ctrl+A selects every chat on show.
    if (hw.isControlPressed && k == LogicalKeyboardKey.keyA) {
      setState(() => _picked = {for (final r in _rows) if (r.chat != null) r.chat!.uuid});
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape && _picked.length > 1) {
      if (_sel != null) _select(_sel!);
      return KeyEventResult.handled;
    }
    if (hw.isControlPressed && k == LogicalKeyboardKey.keyN) {
      newClaudeChat(context, project: row?.g.project);
      return KeyEventResult.handled;
    }

    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      final down = k == LogicalKeyboardKey.arrowDown;
      i = i < 0 ? 0 : math.max(0, math.min(_rows.length - 1, i + (down ? 1 : -1)));
      _select(_rows[i].key, down: down, extend: hw.isShiftPressed);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.pageUp) {
      final down = k == LogicalKeyboardKey.pageDown;
      i = math.max(0, math.min(_rows.length - 1, (i < 0 ? 0 : i) + (down ? 12 : -12)));
      _select(_rows[i].key, down: down, extend: hw.isShiftPressed);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.home) {
      _select(_rows.first.key, down: false, extend: hw.isShiftPressed);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.end) {
      _select(_rows.last.key, extend: hw.isShiftPressed);
      return KeyEventResult.handled;
    }
    if (row == null) {
      if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
        _select(_rows.first.key, down: false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Left folds the group up (from a chat too, landing on its group);
    // Right opens it, and a second Right steps into its first chat.
    if (k == LogicalKeyboardKey.arrowLeft) {
      setState(() => _collapsed.add(row.g.id));
      _select('g:${row.g.id}', down: false);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      if (row.chat == null) {
        if (_collapsed.contains(row.g.id)) {
          setState(() => _collapsed.remove(row.g.id));
        } else if (row.g.list.isNotEmpty) {
          _select('c:${row.g.list.first.uuid}');
        }
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.space) {
      if (row.chat != null) {
        openClaudeIm(context.read<WindowManager>(), row.chat!);
      } else {
        _toggle(row.g.id);
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.f2 && row.chat != null) {
      renameChat(context, row.chat!);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.delete && (row.chat != null || _picked.isNotEmpty)) {
      final cs = _pickedChats;
      deleteChats(context, cs.isEmpty ? [row.chat!] : cs);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu || (k == LogicalKeyboardKey.f10 && hw.isShiftPressed)) {
      _menuForSelected();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------- rows

  List<XpPopupItem> _groupMenu(_Group g) {
    final wm = context.read<WindowManager>();
    final open = !_collapsed.contains(g.id);
    return [
      XpPopupItem(open ? 'Collapse Group' : 'Expand Group', () => _toggle(g.id)),
      if (g.id != '__archived__')
        XpPopupItem(g.project == null ? 'New Chat' : 'New Chat in "${g.label}"', () => newClaudeChat(context, project: g.project)),
      if (g.project != null) XpPopupItem('Open Project as Web Page', () => wm.open(claudeWebWindow(path: '/project/${g.project}'))),
      const XpPopupItem.sep(),
      XpPopupItem('Move Group Up', () => _moveGroupStep(g.id, -1)),
      XpPopupItem('Move Group Down', () => _moveGroupStep(g.id, 1)),
      if (api.groupOrder.isNotEmpty) XpPopupItem('Reset Group Order', () => api.setGroupOrder(const [])),
    ];
  }

  Widget _headerRow(_Group g) {
    final key = 'g:${g.id}';
    final sel = _sel == key;
    final open = !_collapsed.contains(g.id);
    final style = sel ? Xp.textBold.copyWith(color: Colors.white) : Xp.textBold;

    Widget line({bool feedback = false}) => Container(
          key: (sel && !feedback) ? _selRowKey : null,
          color: feedback ? Xp.menuBlue : (sel ? Xp.selection : Colors.transparent),
          padding: const EdgeInsets.fromLTRB(2, 4, 2, 2),
          child: Row(mainAxisSize: feedback ? MainAxisSize.min : MainAxisSize.max, children: [
            Icon(open ? Icons.arrow_drop_down : Icons.arrow_right, size: 18, color: sel && !feedback ? Colors.white : null),
            if (feedback)
              Text('${g.label} (${g.list.length})', style: Xp.textBold)
            else
              Expanded(child: Text('${g.label} (${g.list.length})', style: style, overflow: TextOverflow.ellipsis)),
          ]),
        );

    void menu(Offset at) {
      _listFocus.requestFocus();
      _select(key);
      xpPopup(context, at, _groupMenu(g));
    }

    return DragTarget<String>(
      onWillAcceptWithDetails: (d) {
        final ok = d.data != g.id;
        if (ok) setState(() => _dropTarget = g.id);
        return ok;
      },
      onLeave: (_) => setState(() => _dropTarget = null),
      onAcceptWithDetails: (d) {
        setState(() => _dropTarget = null);
        _moveGroup(d.data, g.id);
        _select('g:${d.data}');
      },
      builder: (context, _, __) => Container(
        decoration: _dropTarget == g.id
            ? const BoxDecoration(border: Border(top: BorderSide(color: Xp.selection, width: 2), bottom: BorderSide(color: Xp.selection, width: 2)))
            : null,
        child: Draggable<String>(
          data: g.id,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: Material(
            elevation: 3,
            child: Opacity(opacity: 0.85, child: line(feedback: true)),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: line()),
          onDragStarted: () {
            _listFocus.requestFocus();
            _select(key);
          },
          child: GestureDetector(
            onTap: () {
              _listFocus.requestFocus();
              _select(key);
              _toggle(g.id);
            },
            onSecondaryTapUp: (d) => menu(d.globalPosition),
            onLongPressStart: (d) => menu(d.globalPosition),
            child: line(),
          ),
        ),
      ),
    );
  }

  Widget _chatRow(_Group g, ClaudeChat c, WindowManager wm) {
    final key = 'c:${c.uuid}';
    final focused = _sel == key;
    final sel = _picked.contains(c.uuid);
    var style = g.dim ? Xp.textGrey : Xp.text;
    if (sel) style = style.copyWith(color: Colors.white);
    final open = wm.byId(claudeImId(c.uuid)) != null;
    void menu(Offset at) {
      _listFocus.requestFocus();
      if (!_picked.contains(c.uuid)) _select(key);
      _chatMenu(c, at);
    }

    return GestureDetector(
      onTap: () => _click(key),
      onDoubleTap: () => openClaudeIm(wm, c),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: Container(
        key: focused ? _selRowKey : null,
        decoration: BoxDecoration(
          color: sel ? Xp.selection : Colors.transparent,
          // A dotted-looking outline marks where the keyboard is when several are selected.
          border: Border.all(
              color: focused && (_picked.length > 1 || !sel) ? const Color(0xFF808080) : Colors.transparent, width: 1),
        ),
        padding: const EdgeInsets.fromLTRB(21, 1, 3, 1),
        child: Row(children: [
          if (c.starred) Icon(Icons.star, size: 13, color: sel ? Colors.white : const Color(0xFFE0A000)),
          if (c.starred) const SizedBox(width: 3),
          Expanded(child: Text(c.title, style: style, overflow: TextOverflow.ellipsis)),
          if (open) Icon(Icons.chat, size: 13, color: sel ? Colors.white : Xp.selection),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    _groups = _buildGroups();
    _rows = [
      for (final g in _groups)
        if (g.shown) ...[
          _Row.group(g),
          if (!_collapsed.contains(g.id)) for (final c in g.list) _Row.chat(g, c),
        ],
    ];
    // Chats that went away (archived, deleted, folded up) drop out of the
    // selection; the focus lands on whatever now sits where it was.
    final visibleChats = {for (final r in _rows) if (r.chat != null) r.chat!.uuid};
    _picked.removeWhere((u) => !visibleChats.contains(u));
    final at = _sel == null ? -1 : _rows.indexWhere((r) => r.key == _sel);
    if (at >= 0) {
      _lastSelIndex = at;
    } else if (_sel != null) {
      _sel = _rows.isEmpty ? null : _rows[math.min(_lastSelIndex, _rows.length - 1)].key;
      _anchor = _sel;
      if (_picked.isEmpty && _sel != null && _sel!.startsWith('c:')) _picked = {_sel!.substring(2)};
    }
    final selected = _selectedChat;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      XpMenuBar(menus: [
        (
          'My Claude',
          [
            MenuBarEntry('New Chat', () => newClaudeChat(context), shortcut: 'Ctrl+N'),
            MenuBarEntry('Refresh List', () => api.refresh(), shortcut: 'F5'),
            const MenuBarEntry.separator(),
            MenuBarEntry('Reset Group Order', api.groupOrder.isEmpty ? null : () => api.setGroupOrder(const [])),
            const MenuBarEntry.separator(),
            MenuBarEntry('Open claude.ai (Full Site)', () => wm.open(claudeWebWindow())),
            MenuBarEntry('Sign In...', () => wm.open(claudeWebWindow(path: '/login'))),
            const MenuBarEntry.separator(),
            MenuBarEntry('Close', () => wm.close(widget.w.id)),
          ]
        ),
        (
          'Window',
          [
            if (widget.w.dock != DockSide.left) MenuBarEntry('Dock to Left Side', () => wm.dockTo(widget.w.id, DockSide.left)),
            if (widget.w.dock != DockSide.right)
              MenuBarEntry('Dock to Right Side', () => wm.dockTo(widget.w.id, DockSide.right)),
            if (widget.w.dock != DockSide.none) MenuBarEntry('Undock', () => wm.dockTo(widget.w.id, DockSide.none)),
          ]
        ),
      ]),
      Container(
        height: 58,
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [Color(0xFFC96442), Color(0xFFE8875B), Color(0xFFF2B48F)]),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: const Row(children: [
          Icon(Icons.auto_awesome, color: Colors.white, size: 34),
          SizedBox(width: 8),
          Text('Claude',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  shadows: [Shadow(color: Color(0x88000000), offset: Offset(1, 1))])),
        ]),
      ),
      // The hidden claude.ai page that does the talking.
      SizedBox(width: 1, height: 1, child: Opacity(opacity: 0, child: WebViewWidget(controller: api.controller))),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Text(
          switch (api.link) {
            ClaudeLink.starting => 'Signing on...',
            ClaudeLink.ready => api.loading
                ? 'Updating...'
                : _picked.length > 1
                    ? '${_picked.length} of ${api.chats.length} chats selected'
                    : '${api.chats.length} chats',
            ClaudeLink.signedOut => 'Not signed in to claude.ai',
            ClaudeLink.failed => 'Could not reach Claude: ${api.error ?? ''}',
          },
          style: api.link == ClaudeLink.failed || api.link == ClaudeLink.signedOut
              ? Xp.text.copyWith(color: const Color(0xFFAA0000))
              : Xp.textBold,
          overflow: TextOverflow.ellipsis,
          maxLines: 2,
        ),
      ),
      Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
          child: api.link == ClaudeLink.signedOut
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Padding(
                      padding: EdgeInsets.all(10),
                      child: Text('Sign in to claude.ai once in the Claude web window, then press Refresh.',
                          style: Xp.text, textAlign: TextAlign.center),
                    ),
                    XpButton(label: 'Sign In', isDefault: true, onPressed: () => wm.open(claudeWebWindow(path: '/login'))),
                  ]),
                )
              : CallbackShortcuts(
                  bindings: {const SingleActivator(LogicalKeyboardKey.f5): () => api.refresh()},
                  child: Focus(
                    focusNode: _listFocus,
                    autofocus: true,
                    onKeyEvent: _onKey,
                    child: ListView(children: [
                      for (final r in _rows) r.chat == null ? _headerRow(r.g) : _chatRow(r.g, r.chat!, wm),
                    ]),
                  ),
                ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(6),
        child: Wrap(spacing: 4, runSpacing: 4, alignment: WrapAlignment.center, children: [
          XpButton(label: 'IM', minWidth: 50, onPressed: selected == null ? null : () => openClaudeIm(wm, selected)),
          XpButton(label: 'New', minWidth: 50, onPressed: () => newClaudeChat(context)),
          XpButton(label: 'Refresh', minWidth: 60, onPressed: api.loading ? null : () => api.refresh()),
        ]),
      ),
    ]);
  }
}

// ======================================================================
// IM window

DeskWindow claudeImWindow(String uuid, String title) => DeskWindow(
      id: claudeImId(uuid),
      title: '$title - Instant Message',
      icon: Icons.chat,
      size: const Size(560, 520),
      minSize: const Size(300, 260),
      content: (c, w) => _ClaudeIm(key: ValueKey(uuid), uuid: uuid, w: w),
    );

class _ClaudeIm extends StatefulWidget {
  const _ClaudeIm({super.key, required this.uuid, required this.w});
  final String uuid;
  final DeskWindow w;

  @override
  State<_ClaudeIm> createState() => _ClaudeImState();
}

class _ClaudeImState extends State<_ClaudeIm> {
  final api = ClaudeApi.instance;
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  List<ClaudeLine> _lines = [];
  String? _leaf;
  bool _loading = true;
  bool _replying = false;
  String? _error;
  String? _note;
  bool _web = false;
  WebViewController? _webC;
  final _webBox = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  ClaudeChat get _chat =>
      api.chat(widget.uuid) ?? ClaudeChat(uuid: widget.uuid, name: '', updated: DateTime.now());

  Future<void> _reload({String? tagLast}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (lines, leaf, name) = await api.messages(widget.uuid);
      if (!mounted) return;
      // Remember who answered the reply that just came in.
      if (tagLast != null) {
        for (final l in lines.reversed) {
          if (l.mine) break;
          if (l.uuid != null) {
            api.tagLine(l.uuid!, tagLast);
            l.tag = tagLast;
            break;
          }
        }
      }
      setState(() {
        _lines = lines;
        _leaf = leaf;
      });
      if (name.isNotEmpty) context.read<WindowManager>().setTitle(widget.w.id, '$name - Instant Message');
      _toBottom();
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _replying) return;
    _input.clear();
    final model = api.modelFor(widget.uuid);
    final effort = api.effortFor(widget.uuid);
    final reply = ClaudeLine(mine: false, text: '', tag: claudeTag(model.isEmpty ? _chat.model : model, effort));
    setState(() {
      _lines.add(ClaudeLine(mine: true, text: text));
      _lines.add(reply);
      _replying = true;
      _error = null;
      _note = null;
    });
    _toBottom();
    try {
      final sent = await api.send(widget.uuid, text, _leaf, model, effort, (d) {
        if (!mounted) return;
        setState(() => reply.text += d);
        _toBottom();
      });
      final tag = claudeTag(sent.modelSent ? model : _chat.model, sent.effortSent ? effort : null);
      if (mounted) {
        setState(() {
          reply.tag = tag;
          if (model.isNotEmpty && !sent.modelSent) {
            _note = 'claude.ai turned down ${claudeModelLabel(model)}, so it answered with its default.';
          } else if (effort.isNotEmpty && !sent.effortSent) {
            _note = 'claude.ai turned down the effort setting, so it was sent without it.';
          }
        });
      }
      // Get the real message ids (and the title Claude gave a new chat).
      await _reload(tagLast: tag);
      unawaited(api.refresh());
    } catch (e) {
      if (mounted) {
        setState(() {
          if (reply.text.isEmpty) _lines.remove(reply);
          _error = '$e'.replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _replying = false);
      _inputFocus.requestFocus();
    }
  }

  WebViewController _webController() {
    final existing = _webC;
    if (existing != null) return existing;
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(kClaudeDesktopUa)
      ..setBackgroundColor(Colors.white);
    addWebMenu(c, _webBox, _webMenu);
    c
      ..setNavigationDelegate(NavigationDelegate(onPageFinished: (_) async {
        try {
          await c.runJavaScript(kHideSidebarJs);
          await c.runJavaScript(kWebMenuJs);
        } catch (_) {}
      }))
      ..loadRequest(Uri.parse('https://claude.ai/chat/${widget.uuid}'));
    _webC = c;
    return c;
  }

  void _webMenu(WebMenuInfo info) {
    final c = _webC;
    if (c == null || !mounted) return;
    final wm = context.read<WindowManager>();
    void copy(String t) => Clipboard.setData(ClipboardData(text: t));
    xpPopup(context, info.at, [
      if (info.link != null) ...[
        XpPopupItem('Open Link in Browser', () => context.read<Desk>().openBrowser(info.link), bold: true),
        XpPopupItem('Copy Link', () => copy(info.link!)),
        const XpPopupItem.sep(),
      ],
      if (info.selection != null) ...[
        XpPopupItem('Copy', () => copy(info.selection!), bold: info.link == null),
        const XpPopupItem.sep(),
      ],
      XpPopupItem('Back', () => c.goBack()),
      XpPopupItem('Forward', () => c.goForward()),
      XpPopupItem('Refresh', () => c.reload()),
      const XpPopupItem.sep(),
      XpPopupItem('Back to IM View', () => setState(() => _web = false)),
      XpPopupItem('Open in Full Claude Window', () => wm.open(claudeWebWindow(path: '/chat/${widget.uuid}'))),
    ]);
  }

  String _allText() => _lines.map((l) => '${l.mine ? 'You' : (l.tag ?? 'Claude')}: ${l.text}').join('\n\n');

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    final chat = _chat;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      XpMenuBar(menus: [
        (
          'File',
          [
            MenuBarEntry('New Chat', () => newClaudeChat(context, project: chat.project), shortcut: 'Ctrl+N'),
            MenuBarEntry('Buddy List', () => wm.open(claudeBuddyListWindow())),
            const MenuBarEntry.separator(),
            MenuBarEntry('Close', () => wm.close(widget.w.id)),
          ]
        ),
        (
          'Edit',
          [
            MenuBarEntry('Copy Whole Conversation', () => Clipboard.setData(ClipboardData(text: _allText()))),
            MenuBarEntry('Copy Last Reply', () {
              final last = _lines.lastWhere((l) => !l.mine, orElse: () => ClaudeLine(mine: false, text: ''));
              Clipboard.setData(ClipboardData(text: last.text));
            }),
          ]
        ),
        (
          'View',
          [
            MenuBarEntry('IM View', () => setState(() => _web = false), checked: !_web),
            MenuBarEntry('Web Page View', () => setState(() => _web = true), checked: _web),
            const MenuBarEntry.separator(),
            MenuBarEntry('Refresh', () => _web ? _webC?.reload() : _reload(), shortcut: 'F5'),
          ]
        ),
        (
          'Chat',
          [
            for (final i in chatMenuItems(context, chat, fromList: false))
              i.label == null ? const MenuBarEntry.separator() : MenuBarEntry(i.label, i.onTap),
          ]
        ),
      ]),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: _web ? _webView() : _imView(),
        ),
      ),
    ]);
  }

  Widget _webView() {
    final c = _webController();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        XpButton(label: '< Back', minWidth: 60, onPressed: () => c.goBack()),
        const SizedBox(width: 4),
        XpButton(label: 'Forward >', minWidth: 70, onPressed: () => c.goForward()),
        const SizedBox(width: 4),
        XpButton(label: 'Refresh', minWidth: 60, onPressed: () => c.reload()),
        const Spacer(),
        XpButton(label: 'IM View', minWidth: 60, onPressed: () => setState(() => _web = false)),
      ]),
      const SizedBox(height: 4),
      Expanded(
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: Xp.fieldBorder)),
          child: KeyedSubtree(key: _webBox, child: WebViewWidget(controller: c)),
        ),
      ),
    ]);
  }

  Widget _imView() {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f5): _reload,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            newClaudeChat(context, project: _chat.project),
        const SingleActivator(LogicalKeyboardKey.f2): () => renameChat(context, _chat),
      },
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          flex: 3,
          child: Container(
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
            child: _loading && _lines.isEmpty
                ? const Center(child: Text('Loading conversation...', style: Xp.textGrey))
                : SelectionArea(
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(6),
                      itemCount: _lines.length,
                      itemBuilder: (_, i) => _line(_lines[i]),
                    ),
                  ),
          ),
        ),
        _toolbar(),
        Focus(
          onKeyEvent: (node, e) {
            if (e is KeyDownEvent &&
                (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
                !HardwareKeyboard.instance.isShiftPressed) {
              _send();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Container(
            height: 84,
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Xp.fieldBorder)),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextField(
              controller: _input,
              focusNode: _inputFocus,
              maxLines: null,
              expands: true,
              style: Xp.text,
              decoration: const InputDecoration(border: InputBorder.none, isDense: true),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: Text(
              _error != null
                  ? 'Problem: $_error'
                  : _replying
                      ? 'Claude is typing...'
                      : (_note ?? ''),
              style: Xp.text.copyWith(fontSize: 11, color: _error != null ? const Color(0xFFAA0000) : const Color(0xFF606060)),
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
            ),
          ),
          const SizedBox(width: 6),
          XpButton(label: 'Send', isDefault: true, onPressed: _replying ? null : _send),
        ]),
      ]),
    );
  }

  /// The strip between the conversation and the typing box, like AIM's
  /// font bar: model, effort and rename.
  Widget _toolbar() {
    final model = api.modelFor(widget.uuid);
    final effort = api.effortFor(widget.uuid);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      decoration: const BoxDecoration(
        color: Xp.face,
        border: Border(
          top: BorderSide(color: Colors.white),
          bottom: BorderSide(color: Color(0xFFACA899)),
        ),
      ),
      child: Row(children: [
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
        _ToolButton(
          icon: Icons.memory,
          label: 'Model: ${claudeModelLabel(model)}',
          dropdown: true,
          onPressed: (at) => xpPopup(context, at, [
            for (final m in kClaudeModels)
              XpPopupItem('${m.id == model ? '\u2713 ' : '     '}${m.label}', () => setState(() => api.setModel(widget.uuid, m.id)),
                  bold: m.id == model),
          ]),
        ),
        _ToolButton(
          icon: Icons.speed,
          label: 'Effort: ${claudeEffortLabel(effort)}',
          dropdown: true,
          onPressed: (at) => xpPopup(context, at, [
            for (final e in kClaudeEfforts)
              XpPopupItem('${e == effort ? '\u2713 ' : '     '}${claudeEffortLabel(e)}',
                  () => setState(() => api.setEffort(widget.uuid, e)),
                  bold: e == effort),
          ]),
        ),
        _ToolButton(icon: Icons.edit, label: 'Rename', onPressed: (_) => renameChat(context, _chat)),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _line(ClaudeLine l) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Text.rich(TextSpan(style: Xp.text, children: [
        TextSpan(
          text: l.mine ? 'You: ' : '${l.tag ?? 'Claude'}: ',
          style: TextStyle(color: l.mine ? Xp.imMine : Xp.imTheirs, fontWeight: FontWeight.bold),
        ),
        TextSpan(text: l.text.isEmpty && !l.mine ? '...' : l.text),
      ])),
    );
  }
}

/// A flat toolbar button that lights up under the mouse, XP style.
class _ToolButton extends StatefulWidget {
  const _ToolButton({required this.icon, required this.label, required this.onPressed, this.dropdown = false});
  final IconData icon;
  final String label;
  final bool dropdown;

  /// Gets the point just under the button's left edge, for drop-down menus.
  final void Function(Offset below) onPressed;

  @override
  State<_ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<_ToolButton> {
  bool _hover = false;

  void _press() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    widget.onPressed(box.localToGlobal(Offset(0, box.size.height)));
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: _press,
        child: Container(
          margin: const EdgeInsets.only(right: 2),
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: _hover ? const Color(0xFFC1D2EE) : Colors.transparent,
            border: Border.all(color: _hover ? Xp.selection : Colors.transparent),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(widget.icon, size: 14, color: const Color(0xFF404040)),
            const SizedBox(width: 3),
            Text(widget.label, style: Xp.text.copyWith(fontSize: 12)),
            if (widget.dropdown) const Icon(Icons.arrow_drop_down, size: 14),
          ]),
        ),
      ),
    );
  }
}
