import 'dart:math' as math;

import 'solitaire_model.dart' show PlayingCard, Suit;

/// Blackjack rules, kept apart from the drawing so they can be tested.
///
/// Four-deck shoe, dealer stands on all 17s, blackjack pays 3 to 2, double on
/// any first two cards, split up to four hands (split aces get one card each).

enum BjPhase { betting, playing, dealer, roundOver }

enum BjResult { win, blackjack, push, lose, bust }

class BjHand {
  BjHand(this.cards, this.bet, {this.fromSplit = false});
  final List<PlayingCard> cards;
  int bet;
  final bool fromSplit;
  bool done = false;
  bool doubled = false;
  BjResult? result;

  int get total => Blackjack.total(cards);
  bool get soft => Blackjack.isSoft(cards);
  bool get busted => total > 21;
  bool get blackjack => !fromSplit && cards.length == 2 && total == 21;
}

class Blackjack {
  Blackjack({this.decks = 4, int? seed, this.bank = Blackjack.kStartBank}) : _rng = math.Random(seed) {
    _shuffle();
  }

  static const kStartBank = 1000;
  static const kMinBet = 10;
  static const kMaxBet = 500;
  static const kBetStep = 10;

  final int decks;
  final math.Random _rng;
  int bank;
  int bet = 50;
  BjPhase phase = BjPhase.betting;
  List<PlayingCard> shoe = [];
  List<PlayingCard> dealer = [];
  List<BjHand> hands = [];
  int active = 0;

  /// True right after the shoe was shuffled, so the window can say so.
  bool justShuffled = false;

  // ------------------------------------------------------------ values

  static int _value(PlayingCard c) => c.rank == 1 ? 1 : math.min(c.rank, 10);

  static int total(List<PlayingCard> cards) {
    var sum = 0;
    var ace = false;
    for (final c in cards) {
      sum += _value(c);
      if (c.rank == 1) ace = true;
    }
    return ace && sum + 10 <= 21 ? sum + 10 : sum;
  }

  static bool isSoft(List<PlayingCard> cards) {
    var sum = 0;
    var ace = false;
    for (final c in cards) {
      sum += _value(c);
      if (c.rank == 1) ace = true;
    }
    return ace && sum + 10 <= 21;
  }

  int get dealerTotal => total(dealer);
  bool get dealerBlackjack => dealer.length == 2 && dealerTotal == 21;
  bool get holeHidden => dealer.length > 1 && !dealer[1].faceUp;

  /// What the player can see of the dealer's hand.
  int get dealerShowing => holeHidden ? total([dealer[0]]) : dealerTotal;

  BjHand? get hand => phase == BjPhase.playing && active < hands.length ? hands[active] : null;

  // ------------------------------------------------------------ shoe

  void _shuffle() {
    shoe = [
      for (var d = 0; d < decks; d++)
        for (final s in Suit.values)
          for (var r = 1; r <= 13; r++) PlayingCard(s, r),
    ]..shuffle(_rng);
    justShuffled = true;
  }

  /// Cards left before the shoe is shuffled again (about a quarter of it).
  int get _cutCard => decks * 13;

  PlayingCard _draw({bool faceUp = true}) {
    if (shoe.isEmpty) _shuffle();
    return shoe.removeLast()..faceUp = faceUp;
  }

  /// Tests: the next cards dealt come out in this order.
  void stack(List<PlayingCard> cards) => shoe.addAll(cards.reversed);

  // ------------------------------------------------------------ betting

  bool get betweenHands => phase == BjPhase.betting || phase == BjPhase.roundOver;
  bool get broke => betweenHands && bank < kMinBet;

  void changeBet(int by) {
    if (!betweenHands) return;
    final top = math.max(kMinBet, math.min(kMaxBet, bank));
    bet = (bet + by).clamp(kMinBet, top).toInt();
  }

  bool get canDeal => betweenHands && bank >= kMinBet;

  // ------------------------------------------------------------ actions

  void deal({bool reshuffle = true}) {
    if (!canDeal) return;
    justShuffled = false;
    if (reshuffle && shoe.length < _cutCard) _shuffle();
    if (bet > bank) bet = math.max(kMinBet, bank - bank % kBetStep);
    bank -= bet;
    final p1 = _draw();
    final d1 = _draw();
    final p2 = _draw();
    final d2 = _draw(faceUp: false);
    hands = [BjHand([p1, p2], bet)];
    dealer = [d1, d2];
    active = 0;
    phase = BjPhase.playing;
    // The dealer peeks under an ace or a ten; naturals end the round at once.
    if (dealerBlackjack || hands[0].blackjack) {
      _settle();
    } else if (hands[0].total == 21) {
      _next();
    }
  }

  bool get canHit => hand != null;
  bool get canStand => hand != null;
  bool get canDouble {
    final h = hand;
    return h != null && h.cards.length == 2 && bank >= h.bet;
  }

  bool get canSplit {
    final h = hand;
    return h != null &&
        h.cards.length == 2 &&
        _value(h.cards[0]) == _value(h.cards[1]) &&
        hands.length < 4 &&
        bank >= h.bet;
  }

  void hit() {
    final h = hand;
    if (h == null) return;
    h.cards.add(_draw());
    if (h.total >= 21) _next();
  }

  void stand() {
    if (hand == null) return;
    _next();
  }

  void doubleDown() {
    if (!canDouble) return;
    final h = hand!;
    bank -= h.bet;
    h.bet *= 2;
    h.doubled = true;
    h.cards.add(_draw());
    _next();
  }

  void split() {
    if (!canSplit) return;
    final h = hand!;
    final aces = h.cards[0].rank == 1;
    bank -= h.bet;
    final second = h.cards.removeLast();
    final a = BjHand([h.cards[0], _draw()], h.bet, fromSplit: true);
    final b = BjHand([second, _draw()], h.bet, fromSplit: true);
    hands
      ..removeAt(active)
      ..insertAll(active, [a, b]);
    if (aces) {
      // Split aces get one card each and no more.
      a.done = true;
      b.done = true;
      _next();
    } else if (a.total == 21) {
      _next();
    }
  }

  /// Finishes the current hand and moves to the next one, or to the dealer.
  void _next() {
    if (active < hands.length) hands[active].done = true;
    while (active < hands.length && hands[active].done) {
      active++;
      if (active < hands.length && !hands[active].done && hands[active].total == 21) {
        hands[active].done = true;
      }
    }
    if (active < hands.length) return;
    if (hands.every((h) => h.busted)) {
      dealer[1].faceUp = true;
      _settle();
    } else {
      phase = BjPhase.dealer;
    }
  }

  /// One step of the dealer's turn (turn over the hidden card, or draw).
  /// Returns false once the round is settled.
  bool dealerStep() {
    if (phase != BjPhase.dealer) return false;
    if (holeHidden) {
      dealer[1].faceUp = true;
      return true;
    }
    if (dealerTotal < 17) {
      dealer.add(_draw());
      return true;
    }
    _settle();
    return false;
  }

  /// Plays the dealer's whole turn at once (tests).
  void finishDealer() {
    while (dealerStep()) {}
  }

  void _settle() {
    for (final c in dealer) {
      c.faceUp = true;
    }
    final d = dealerTotal;
    final dBj = dealerBlackjack;
    for (final h in hands) {
      final BjResult r;
      if (h.busted) {
        r = BjResult.bust;
      } else if (h.blackjack && !dBj) {
        r = BjResult.blackjack;
      } else if (dBj) {
        r = h.blackjack ? BjResult.push : BjResult.lose;
      } else if (d > 21 || h.total > d) {
        r = BjResult.win;
      } else if (h.total == d) {
        r = BjResult.push;
      } else {
        r = BjResult.lose;
      }
      h.result = r;
      h.done = true;
      bank += payout(h);
    }
    active = hands.length;
    phase = BjPhase.roundOver;
    if (bet > bank && bank >= kMinBet) bet = math.max(kMinBet, bank - bank % kBetStep);
  }

  /// Chips that come back to the bank for a settled hand (stake included).
  static int payout(BjHand h) => switch (h.result) {
        BjResult.win => h.bet * 2,
        BjResult.blackjack => h.bet + h.bet * 3 ~/ 2,
        BjResult.push => h.bet,
        _ => 0,
      };

  /// Money won or lost on a settled hand.
  static int net(BjHand h) => payout(h) - h.bet;

  /// Starts over with a full bank.
  void newGame() {
    bank = kStartBank;
    bet = 50;
    hands = [];
    dealer = [];
    active = 0;
    phase = BjPhase.betting;
    _shuffle();
  }
}
