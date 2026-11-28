/// What kind of image some bytes are, from their first bytes: photos from
/// the phone are JPEG, those made on a computer PNG.
library;

import 'dart:typed_data';

typedef ImageType = ({String extension, String mimeType});

const _jpeg = (extension: 'jpg', mimeType: 'image/jpeg');
const _png = (extension: 'png', mimeType: 'image/png');

/// PNG or JPEG by their signatures; JPEG when neither matches.
ImageType imageTypeOf(Uint8List bytes) {
  const png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length >= png.length) {
    var same = true;
    for (var i = 0; i < png.length; i++) {
      if (bytes[i] != png[i]) same = false;
    }
    if (same) return _png;
  }
  return _jpeg;
}

/// [base] with the extension [bytes] call for, as a file name.
String imageFileName(Uint8List bytes, {String base = 'fjelia_photo'}) {
  final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return '$safe.${imageTypeOf(bytes).extension}';
}
