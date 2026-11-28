import 'dart:typed_data';

import 'package:fjelia_ui/image_type.dart';
import 'package:test/test.dart';

void main() {
  test('PNG and JPEG are told apart by their first bytes', () {
    final png = Uint8List.fromList([
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      1,
    ]);
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1]);
    expect(imageTypeOf(png), (extension: 'png', mimeType: 'image/png'));
    expect(imageTypeOf(jpeg), (extension: 'jpg', mimeType: 'image/jpeg'));
    expect(imageTypeOf(Uint8List(3)).extension, 'jpg');
    expect(imageFileName(png), 'fjelia_photo.png');
    expect(imageFileName(jpeg, base: 'Kim / run'), 'Kim___run.jpg');
  });
}
