import 'package:classic_desk/desk/lock_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('password is checked, saved hashed, and can be removed', () async {
    SharedPreferences.setMockInitialValues({});
    final lock = DeskLock.instance;
    await lock.load();
    expect(lock.locked, isTrue); // Welcome screen at start by default
    expect(lock.hasPassword, isFalse);
    expect(lock.checkPassword(''), isTrue);

    await lock.setPassword('Secret1', hint: 'the usual');
    expect(lock.hasPassword, isTrue);
    expect(lock.checkPassword('Secret1'), isTrue);
    expect(lock.checkPassword('secret1'), isFalse);
    final p = await SharedPreferences.getInstance();
    expect(p.getString('user.hash'), isNot(contains('Secret1')));

    await lock.load();
    expect(lock.checkPassword('Secret1'), isTrue);
    expect(lock.hint, 'the usual');

    await lock.setPassword('');
    expect(lock.hasPassword, isFalse);
    expect(lock.hint, '');
  });

  test('name falls back to the AIM screen name', () async {
    SharedPreferences.setMockInitialValues({'user.lockAtStart': false});
    final lock = DeskLock.instance;
    await lock.load();
    expect(lock.locked, isFalse);
    expect(lock.displayName('BobSN'), 'BobSN');
    expect(lock.displayName(''), 'Desktop User');
    await lock.update(name: '  Sam ');
    expect(lock.displayName('BobSN'), 'Sam');
    lock.lock();
    expect(lock.locked, isTrue);
    lock.unlock();
    expect(lock.locked, isFalse);
  });
}
