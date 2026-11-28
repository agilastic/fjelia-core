/// Shared image save/share for Fjelia mobile + desktop. Platform plugins
/// (`gal`, `share_plus`) stay behind this; no app-local copy.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'image_type.dart';

export 'image_type.dart';

/// Whether this platform has a photo library to save into (the phones);
/// a computer saves to a file the person chooses instead.
bool get canSaveToGallery => Platform.isIOS || Platform.isAndroid;

/// Adds an image to the photo library. True when it is there; false when
/// the person declined access, or on any other failure.
Future<bool> fjeliaSaveImageToGallery(
  Uint8List bytes, {
  String name = 'fjelia_photo',
}) async {
  if (!canSaveToGallery) return false;
  try {
    if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
      return false;
    }
    await Gal.putImageBytes(bytes, name: name);
    return true;
  } on Object {
    return false;
  }
}

/// Share an image through the platform share sheet (`share_plus`), named
/// and typed by what it is (JPEG or PNG). Writes a temp file (bytes aren't
/// shared reliably across platforms). Never throws.
Future<void> fjeliaShareImage(
  Uint8List bytes, {
  String name = 'fjelia_photo',
  String? text,
}) async {
  try {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/${imageFileName(bytes, base: name)}');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: imageTypeOf(bytes).mimeType)],
        text: text,
      ),
    );
  } on Object {
    // sharing is best-effort
  }
}
