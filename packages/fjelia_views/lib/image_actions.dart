/// Shared image save/share for Fjelia mobile + desktop. Platform plugins
/// (`image_gallery_saver`, `share_plus`) stay behind this; no app-local copy.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:image_gallery_saver/image_gallery_saver.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Add an image to the device photo gallery/album (mobile; where supported).
/// Returns `true` if the platform reported success; `false` on any error.
Future<bool> fjeliaSaveImageToGallery(
  Uint8List bytes, {
  String name = 'fjelia_image',
  int quality = 100,
}) async {
  try {
    final r = await ImageGallerySaver.saveImage(
      bytes,
      quality: quality,
      name: name,
      isReturnImagePathOfIOS: true,
    );
    return r is Map && (r['isSuccess'] == true || r['isSuccess'] == 'true');
  } on Object {
    return false;
  }
}

/// Share/download an image via the platform share sheet (`share_plus`). Writes
/// a temp file (bytes aren't shared reliably across platforms). Never throws.
Future<void> fjeliaShareImage(
  Uint8List bytes, {
  String name = 'fjelia_image.jpg',
  String mimeType = 'image/jpeg',
  String? text,
}) async {
  try {
    final dir = await getTemporaryDirectory();
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File('${dir.path}/$safe');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path, mimeType: mimeType)], text: text),
    );
  } on Object {
    // sharing is best-effort
  }
}
