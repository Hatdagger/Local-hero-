import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Right-click (or long-press) on a web page. The page script below stops
/// the page's own menu and tells us what was under the pointer; the window
/// then shows a desktop-style menu there.
class WebMenuInfo {
  WebMenuInfo({required this.at, this.link, this.linkText, this.image, this.selection, this.editable = false});

  /// Where to show the menu, in screen coordinates.
  final Offset at;
  final String? link;
  final String? linkText;
  final String? image;
  final String? selection;
  final bool editable;
}

const kWebMenuChannel = 'DeskMenu';

const kWebMenuJs = r'''
(function () {
  if (window.__deskMenu) return;
  window.__deskMenu = true;
  document.addEventListener('contextmenu', function (e) {
    var t = e.target, link = null, linkText = null, img = null, editable = false;
    for (var el = t; el && el !== document; el = el.parentNode) {
      if (!link && el.tagName === 'A' && el.href) { link = el.href; linkText = (el.innerText || '').trim().slice(0, 200); }
      if (!img && el.tagName === 'IMG' && (el.currentSrc || el.src)) img = el.currentSrc || el.src;
      if (el.isContentEditable || el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') editable = true;
    }
    if (editable) return; // keep the normal paste menu in text boxes
    var sel = String(window.getSelection ? window.getSelection() : '').trim();
    e.preventDefault();
    try {
      DeskMenu.postMessage(JSON.stringify({
        x: e.clientX, y: e.clientY, dpr: window.devicePixelRatio || 1,
        link: link, linkText: linkText, img: img, sel: sel ? sel.slice(0, 500) : null
      }));
    } catch (err) {}
  }, true);
})();
''';

/// Adds the menu channel to a web view. [box] is the key of the widget that
/// holds the web view, so page coordinates can be turned into screen ones.
void addWebMenu(WebViewController c, GlobalKey box, void Function(WebMenuInfo info) onMenu) {
  c.addJavaScriptChannel(kWebMenuChannel, onMessageReceived: (m) {
    try {
      final j = jsonDecode(m.message) as Map<String, dynamic>;
      final ctx = box.currentContext;
      final rb = ctx?.findRenderObject() as RenderBox?;
      if (ctx == null || rb == null) return;
      final flutterDpr = MediaQuery.of(ctx).devicePixelRatio;
      final scale = ((j['dpr'] as num?)?.toDouble() ?? flutterDpr) / flutterDpr;
      final local = Offset((j['x'] as num).toDouble() * scale, (j['y'] as num).toDouble() * scale);
      String? s(String k) {
        final v = j[k];
        return v is String && v.isNotEmpty ? v : null;
      }

      onMenu(WebMenuInfo(
        at: rb.localToGlobal(local),
        link: s('link'),
        linkText: s('linkText'),
        image: s('img'),
        selection: s('sel'),
      ));
    } catch (_) {}
  });
}
