import 'dart:io';

import 'package:classic_desk/desk/archive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('knows which files it can unpack', () {
    expect(canExtract('a.ZIP'), isTrue);
    expect(canExtract('b.rar'), isTrue);
    expect(canExtract('c.7z'), isTrue);
    expect(canExtract('d.txt'), isFalse);
  });

  test('picks a folder name next to the archive that is free', () {
    expect(archiveStem('photos.tar.gz'), 'photos');
    expect(archiveStem('game.v2.7z'), 'game.v2');
    final d = Directory.systemTemp.createTempSync('arc');
    File('${d.path}/pics.zip').writeAsStringSync('x');
    expect(defaultExtractFolder('${d.path}/pics.zip'), '${d.path}/pics');
    Directory('${d.path}/pics').createSync();
    expect(defaultExtractFolder('${d.path}/pics.zip'), '${d.path}/pics (2)');
    d.deleteSync(recursive: true);
  });
}
