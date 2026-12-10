import 'package:classic_desk/desk/blackjack_model.dart';
import 'package:classic_desk/desk/solitaire_model.dart';
import 'package:flutter_test/flutter_test.dart';

PlayingCard c(int rank, [Suit s = Suit.spades]) => PlayingCard(s, rank, faceUp: true);

/// A game whose next cards are [cards] (player, dealer, player, dealer, then draws).
Blackjack stacked(List<PlayingCard> cards, {int bet = 100}) {
  final g = Blackjack(seed: 1)..bet = bet;
  g.stack(cards);
  g.deal(reshuffle: false);
  return g;
}

void main() {
  test('counts aces as 1 or 11', () {
    expect(Blackjack.total([c(1), c(6)]), 17);
    expect(Blackjack.isSoft([c(1), c(6)]), isTrue);
    expect(Blackjack.total([c(1), c(6), c(10)]), 17);
    expect(Blackjack.isSoft([c(1), c(6), c(10)]), isFalse);
    expect(Blackjack.total([c(1), c(1), c(9)]), 21);
    expect(Blackjack.total([c(13), c(12)]), 20);
  });

  test('blackjack pays 3 to 2', () {
    final g = stacked([c(1), c(9), c(13), c(7)]);
    expect(g.phase, BjPhase.roundOver);
    expect(g.hands[0].result, BjResult.blackjack);
    expect(g.bank, Blackjack.kStartBank + 150);
  });

  test('dealer blackjack beats 20, ties a player blackjack', () {
    var g = stacked([c(10), c(1), c(10), c(13)]);
    expect(g.phase, BjPhase.roundOver);
    expect(g.hands[0].result, BjResult.lose);
    expect(g.bank, Blackjack.kStartBank - 100);
    g = stacked([c(1), c(1), c(10), c(13)]);
    expect(g.hands[0].result, BjResult.push);
    expect(g.bank, Blackjack.kStartBank);
  });

  test('hit to bust loses without the dealer drawing', () {
    final g = stacked([c(10), c(9), c(6), c(8), c(9)]);
    g.hit();
    expect(g.hands[0].result, BjResult.bust);
    expect(g.dealer.length, 2);
    expect(g.bank, Blackjack.kStartBank - 100);
  });

  test('dealer draws to 17 and stands', () {
    final g = stacked([c(10), c(9), c(8), c(6), c(2), c(5)]);
    g.stand();
    expect(g.phase, BjPhase.dealer);
    g.finishDealer();
    expect(g.dealerTotal, 17); // 9 + 6 + 2
    expect(g.hands[0].result, BjResult.win);
    expect(g.bank, Blackjack.kStartBank + 100);
  });

  test('double down doubles the bet and takes one card', () {
    final g = stacked([c(6), c(10), c(5), c(7), c(10), c(10)]);
    expect(g.canDouble, isTrue);
    g.doubleDown();
    expect(g.hands[0].cards.length, 3);
    expect(g.hands[0].bet, 200);
    g.finishDealer();
    expect(g.hands[0].result, BjResult.win); // 21 against the dealer's 17
    expect(g.bank, Blackjack.kStartBank + 200);
  });

  test('split makes two hands, split aces get one card each', () {
    var g = stacked([c(8), c(10), c(8, Suit.hearts), c(7), c(3), c(2)]);
    expect(g.canSplit, isTrue);
    g.split();
    expect(g.hands.length, 2);
    expect(g.hands[0].cards.map((x) => x.rank), [8, 3]);
    expect(g.hands[1].cards.map((x) => x.rank), [8, 2]);
    expect(g.bank, Blackjack.kStartBank - 200);
    expect(g.active, 0);

    g = stacked([c(1), c(10), c(1, Suit.hearts), c(7), c(13), c(5)]);
    g.split();
    expect(g.phase, BjPhase.dealer);
    expect(g.hands[0].blackjack, isFalse); // 21 after a split is not a blackjack
    g.finishDealer();
    expect(g.hands[0].result, BjResult.win);
    expect(g.hands[1].result, BjResult.lose); // 16 against 17
  });

  test('bet stays inside the bank', () {
    final g = Blackjack(seed: 2)..bank = 30;
    g.changeBet(0);
    expect(g.bet, 30);
    g.changeBet(-100);
    expect(g.bet, Blackjack.kMinBet);
    g.bank = 5;
    expect(g.canDeal, isFalse);
    expect(g.broke, isTrue);
    g.newGame();
    expect(g.bank, Blackjack.kStartBank);
  });
}
