import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'blackjack_model.dart';
import 'solitaire.dart' show paintCard;
import 'solitaire_model.dart' show PlayingCard, Suit;
import 'window_manager.dart';
import 'xp_theme.dart';

DeskWindow blackjackWindow() => DeskWindow(
      id: 'blackjack',
      title: 'Blackjack',
      icon: Icons.casino,
      size: const Size(680, 520),
      minSize: const Size(460, 380),
      content: (c, w) => _BlackjackView(w: w),
    );

const _felt = Color(0xFF0B7A2C);
const _bankKey = 'blackjack.bank';
const _betKey = 'blackjack.bet';

/// Where everything sits on the table for a given size.
class _Layout {
  _Layout(Size s) : size = s {
    gap = math.max(8.0, s.width * 0.016);
    cardH = math.min((s.height - gap * 4 - 44) / 2, s.width / 6 * 1.4);
    cardH = math.max(cardH, 50);
    cardW = cardH / 1.4;
    step = cardW * 0.3;
    dealerTop = gap + 18;
    playerTop = s.height - gap - cardH;
  }
  final Size size;
  late double gap, cardW, cardH, step, dealerTop, playerTop;

  /// The shoe, top right: click it (or press Space) for a card.
  Rect get shoe => Rect.fromLTWH(size.width - gap - cardW - 6, dealerTop, cardW + 6, cardH);

  double handWidth(int cards) => cardW + math.max(0, cards - 1) * step;

  /// Left edge of each player hand, spread across the table.
  List<double> handLefts(List<BjHand> hands) {
    final widths = [for (final h in hands) handWidth(h.cards.length)];
    final space = gap * 3;
    final all = widths.fold<double>(0, (a, b) => a + b) + space * (hands.length - 1);
    var x = math.max(gap, (size.width - all) / 2);
    final lefts = <double>[];
    for (final w in widths) {
      lefts.add(x);
      x += w + space;
    }
    return lefts;
  }
}

class _BlackjackView extends StatefulWidget {
  const _BlackjackView({required this.w});
  final DeskWindow w;

  @override
  State<_BlackjackView> createState() => _BlackjackState();
}

class _BlackjackState extends State<_BlackjackView> {
  final _game = Blackjack();
  final _focus = FocusNode();
  _Layout? _layout;
  Timer? _dealerTimer;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _dealerTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final bank = p.getInt(_bankKey);
      final bet = p.getInt(_betKey);
      if (!mounted) return;
      setState(() {
        if (bank != null) _game.bank = bank;
        if (bet != null) _game.bet = bet;
        _game.changeBet(0);
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  /// The bank is saved between hands (leaving in the middle of a hand gives
  /// the bet back).
  Future<void> _save() async {
    if (!_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      final atStake = _game.betweenHands ? 0 : _game.hands.fold<int>(0, (a, h) => a + h.bet);
      await p.setInt(_bankKey, _game.bank + atStake);
      await p.setInt(_betKey, _game.bet);
    } catch (_) {}
  }

  // ------------------------------------------------------------ actions

  void _act(void Function() f) {
    setState(f);
    _afterAction();
  }

  void _afterAction() {
    if (_game.phase == BjPhase.dealer) {
      _dealerTimer ??= Timer.periodic(const Duration(milliseconds: 550), (_) {
        if (!mounted) return;
        setState(() {
          if (!_game.dealerStep()) {
            _dealerTimer?.cancel();
            _dealerTimer = null;
          }
        });
        if (_game.phase == BjPhase.roundOver) _save();
      });
    } else if (_game.phase == BjPhase.roundOver) {
      _save();
    }
  }

  void _deal() {
    if (_game.canDeal) _act(_game.deal);
  }

  /// Space or a click on the shoe: deal a new hand between hands, otherwise
  /// take a card.
  void _shoe() {
    if (_game.betweenHands) {
      _deal();
    } else if (_game.canHit) {
      _act(_game.hit);
    }
  }

  void _bet(int by) {
    if (!_game.betweenHands) return;
    setState(() => _game.changeBet(by));
    _save();
  }

  void _newGame() {
    _dealerTimer?.cancel();
    _dealerTimer = null;
    setState(_game.newGame);
    _save();
  }

  void _tapUp(TapUpDetails d) {
    _focus.requestFocus();
    final l = _layout;
    if (l != null && l.shoe.contains(d.localPosition)) _shoe();
  }

  // ------------------------------------------------------------ build

  String get _message {
    final g = _game;
    if (g.broke) return "You're out of chips. Game > New Game (F2) starts again with ${Blackjack.kStartBank}.";
    switch (g.phase) {
      case BjPhase.betting:
        return 'Set your bet, then Deal (Space).';
      case BjPhase.playing:
        final h = g.hand!;
        final which = g.hands.length > 1 ? 'Hand ${g.active + 1}: ' : '';
        return '$which${_totalText(h.cards)}. Hit, Stand${g.canDouble ? ', Double' : ''}${g.canSplit ? ', Split' : ''}?';
      case BjPhase.dealer:
        return 'Dealer plays...';
      case BjPhase.roundOver:
        if (g.dealerBlackjack) return 'Dealer has Blackjack. Deal again (Space).';
        final net = g.hands.fold<int>(0, (a, h) => a + Blackjack.net(h));
        final what = net > 0 ? 'You win $net' : (net < 0 ? 'You lose ${-net}' : 'Even');
        return '$what. Deal again (Space).';
    }
  }

  @override
  Widget build(BuildContext context) {
    final wm = context.read<WindowManager>();
    final g = _game;
    final menus = XpMenuBar(menus: [
      ('Game', [
        MenuBarEntry('Deal', g.canDeal ? _deal : null, shortcut: 'Space'),
        MenuBarEntry('Hit', g.canHit ? () => _act(g.hit) : null, shortcut: 'H'),
        MenuBarEntry('Stand', g.canStand ? () => _act(g.stand) : null, shortcut: 'S'),
        MenuBarEntry('Double Down', g.canDouble ? () => _act(g.doubleDown) : null, shortcut: 'D'),
        MenuBarEntry('Split', g.canSplit ? () => _act(g.split) : null, shortcut: 'P'),
        const MenuBarEntry.separator(),
        MenuBarEntry('Raise Bet', g.betweenHands ? () => _bet(Blackjack.kBetStep) : null, shortcut: 'Up'),
        MenuBarEntry('Lower Bet', g.betweenHands ? () => _bet(-Blackjack.kBetStep) : null, shortcut: 'Down'),
        const MenuBarEntry.separator(),
        MenuBarEntry('New Game', _newGame, shortcut: 'F2'),
        const MenuBarEntry.separator(),
        MenuBarEntry('Exit', () => wm.close(widget.w.id)),
      ]),
    ]);

    final table = LayoutBuilder(builder: (c, box) {
      final l = _layout = _Layout(Size(box.maxWidth, box.maxHeight));
      return GestureDetector(
        onTapUp: _tapUp,
        child: CustomPaint(
          size: Size(box.maxWidth, box.maxHeight),
          painter: _TablePainter(g, l, _message),
        ),
      );
    });

    Widget button(String label, VoidCallback? f, {bool isDefault = false}) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: XpButton(label: label, onPressed: f, isDefault: isDefault, minWidth: 64),
        );

    final buttons = Container(
      color: Xp.face,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Row(children: [
        if (g.betweenHands) ...[
          button('Deal', g.canDeal ? _deal : null, isDefault: true),
          button('-', g.bet > Blackjack.kMinBet ? () => _bet(-Blackjack.kBetStep) : null),
          button('+', g.betweenHands && g.bet < math.min(Blackjack.kMaxBet, g.bank) ? () => _bet(Blackjack.kBetStep) : null),
        ] else ...[
          button('Hit', g.canHit ? () => _act(g.hit) : null, isDefault: true),
          button('Stand', g.canStand ? () => _act(g.stand) : null),
          button('Double', g.canDouble ? () => _act(g.doubleDown) : null),
          button('Split', g.canSplit ? () => _act(g.split) : null),
        ],
        const Spacer(),
      ]),
    );

    return Focus(
      focusNode: _focus,
      autofocus: true,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.space): _shoe,
          const SingleActivator(LogicalKeyboardKey.enter): () {
            if (g.betweenHands) {
              _deal();
            } else if (g.canStand) {
              _act(g.stand);
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyH): () {
            if (g.canHit) _act(g.hit);
          },
          const SingleActivator(LogicalKeyboardKey.keyS): () {
            if (g.canStand) _act(g.stand);
          },
          const SingleActivator(LogicalKeyboardKey.keyD): () {
            if (g.canDouble) _act(g.doubleDown);
          },
          const SingleActivator(LogicalKeyboardKey.keyP): () {
            if (g.canSplit) _act(g.split);
          },
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _bet(Blackjack.kBetStep),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _bet(-Blackjack.kBetStep),
          const SingleActivator(LogicalKeyboardKey.f2): _newGame,
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          menus,
          Expanded(child: ColoredBox(color: _felt, child: table)),
          buttons,
          Container(
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              Text('Bet: ${g.bet}', style: Xp.text.copyWith(fontSize: 11)),
              const Spacer(),
              Text('Bank: ${g.bank}', style: Xp.text.copyWith(fontSize: 11)),
            ]),
          ),
        ]),
      ),
    );
  }
}

String _totalText(List<PlayingCard> cards) {
  final t = Blackjack.total(cards);
  return Blackjack.isSoft(cards) && t != 21 ? 'soft $t' : '$t';
}

// ======================================================================
// Drawing

class _TablePainter extends CustomPainter {
  _TablePainter(this.g, this.l, this.message);
  final Blackjack g;
  final _Layout l;
  final String message;

  TextPainter _text(String s, double size, {Color color = Colors.white, bool bold = true}) => TextPainter(
        text: TextSpan(
            text: s,
            style: TextStyle(fontSize: size, color: color, fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '...',
      )..layout(maxWidth: l.size.width - l.gap * 2);

  @override
  void paint(Canvas canvas, Size size) {
    // Shoe (top right): a few card backs stacked up.
    final back = PlayingCard(Suit.spades, 1); // face down, so only the back shows
    for (var i = 2; i >= 0; i--) {
      final r = Rect.fromLTWH(l.shoe.left + i * 2.0, l.shoe.top + i * 2.0, l.cardW, l.cardH);
      paintCard(canvas, r, back, shadow: i == 2);
    }
    _text('Shoe', 12, bold: false).paint(canvas, Offset(l.shoe.left, l.gap));

    // Dealer.
    final dealerLabel = g.dealer.isEmpty ? 'Dealer' : 'Dealer: ${g.holeHidden ? g.dealerShowing : _totalText(g.dealer)}';
    _text(dealerLabel, 13).paint(canvas, Offset(l.gap, l.gap));
    for (var i = 0; i < g.dealer.length; i++) {
      paintCard(canvas, Rect.fromLTWH(l.gap + i * l.step * 1.4, l.dealerTop, l.cardW, l.cardH), g.dealer[i], shadow: true);
    }

    // Player hands.
    final lefts = l.handLefts(g.hands);
    for (var i = 0; i < g.hands.length; i++) {
      final h = g.hands[i];
      final x = lefts[i];
      final active = g.phase == BjPhase.playing && i == g.active;
      if (active) {
        final box = Rect.fromLTWH(x - 4, l.playerTop - 4, l.handWidth(h.cards.length) + 8, l.cardH + 8);
        canvas.drawRRect(
            RRect.fromRectAndRadius(box, const Radius.circular(6)),
            Paint()
              ..color = const Color(0xFFFFE34D)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.5);
      }
      for (var j = 0; j < h.cards.length; j++) {
        paintCard(canvas, Rect.fromLTWH(x + j * l.step, l.playerTop, l.cardW, l.cardH), h.cards[j], shadow: true);
      }
      final label = '${_totalText(h.cards)}  ·  Bet ${h.bet}${h.doubled ? ' (doubled)' : ''}';
      _text(label, 12, color: active ? const Color(0xFFFFE34D) : Colors.white).paint(canvas, Offset(x, l.playerTop - 20));

      final r = h.result;
      if (r != null) {
        final net = Blackjack.net(h);
        final word = switch (r) {
          BjResult.blackjack => 'Blackjack! +$net',
          BjResult.win => 'Win +$net',
          BjResult.push => 'Push',
          BjResult.lose => 'Lose',
          BjResult.bust => 'Bust',
        };
        final good = r == BjResult.win || r == BjResult.blackjack;
        final tp = _text(word, 14, color: Colors.white);
        final at = Offset(x + l.handWidth(h.cards.length) / 2, l.playerTop + l.cardH / 2);
        final badge = Rect.fromCenter(center: at, width: tp.width + 16, height: tp.height + 8);
        canvas.drawRRect(RRect.fromRectAndRadius(badge, const Radius.circular(5)),
            Paint()..color = good ? const Color(0xE01E6FD9) : (r == BjResult.push ? const Color(0xE0606060) : const Color(0xE0B02020)));
        tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
      }
    }

    // Message across the middle of the table.
    final mid = (l.dealerTop + l.cardH + l.playerTop - 20) / 2;
    final tp = _text(message, 14);
    tp.paint(canvas, Offset((size.width - tp.width) / 2, mid - tp.height / 2));
    if (g.justShuffled && g.betweenHands) {
      final s = _text('The shoe was shuffled.', 11, bold: false);
      s.paint(canvas, Offset((size.width - s.width) / 2, mid + tp.height / 2 + 4));
    }
  }

  @override
  bool shouldRepaint(_TablePainter old) => true;
}
