import 'dart:io';

import 'package:classic_desk/desk/screensaver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('settings survive saving and loading', () async {
    SharedPreferences.setMockInitialValues({});
    final s = ScreenSaver.instance;
    await s.load();
    expect(s.kind, SaverKind.starfield);
    expect(s.waitMinutes, 10);
    s
      ..kind = SaverKind.clock
      ..waitMinutes = 3
      ..clipsDir = '/x/clips'
      ..lockOnResume = true;
    await s.save();
    s.kind = SaverKind.none;
    await s.load();
    expect(s.kind, SaverKind.clock);
    expect(s.waitMinutes, 3);
    expect(s.clipsDir, '/x/clips');
    expect(s.lockOnResume, isTrue);
  });

  test('picks only the right kind of files', () {
    final d = Directory.systemTemp.createTempSync('saver');
    for (final n in ['b.JPG', 'a.png', 'song.mp3', 'clip.mp4', 'notes.txt']) {
      File('${d.path}/$n').writeAsStringSync('x');
    }
    expect(filesIn(d.path, {'.jpg', '.png'}).map((p) => p.split('/').last), ['a.png', 'b.JPG']);
    expect(filesIn(d.path, {'.mp4'}).length, 1);
    expect(filesIn('/nope/missing', {'.mp4'}), isEmpty);
    d.deleteSync(recursive: true);
  });
}
