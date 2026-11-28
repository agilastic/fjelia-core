/// A person's own name and photo, signed with their person key: only they
/// can change what others see of them. Coaches, athletes and the person's
/// own devices take the newest version.
///
/// `{"profile": {"v": 1, "person": …, "name": …, "photo": base64?,
/// "version": …}, "sig": …}`; [version] grows with every change (the time
/// of it, in milliseconds).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';

/// The largest photo a profile carries; the apps make it small first.
const maxProfilePhotoBytes = 200 * 1024;

class Profile {
  const Profile({
    required this.person,
    required this.name,
    required this.version,
    this.photo,
  });

  final String person, name;
  final Uint8List? photo;
  final int version;

  /// Signed with [key], which must be [person]'s.
  Map<String, Object> signed(KeyPair key) {
    if (key.id != person) throw ArgumentError('not this person\'s key');
    final record = <String, Object>{
      'v': 1,
      'person': person,
      'name': name,
      'photo': ?(photo == null ? null : base64.encode(photo!)),
      'version': version,
    };
    return {
      'profile': record,
      'sig': base64.encode(key.sign(utf8.encode(canonicalJson(record)))),
    };
  }

  /// The profile in [signed] if [personKey] (SPKI DER) signed it for its
  /// person and it keeps to the limits; else null.
  static Profile? verified(Map signed, List<int> personKey) {
    try {
      final r = (signed['profile'] as Map).cast<String, dynamic>();
      if (r['v'] != 1 || r['person'] != idOf(personKey)) return null;
      final name = (r['name'] as String).trim();
      final version = r['version'] as int;
      if (name.isEmpty || name.length > 80 || version < 1) return null;
      final photo = switch (r['photo']) {
        null => null,
        final String b => base64.decode(b),
        _ => throw const FormatException('photo'),
      };
      if (photo != null && photo.length > maxProfilePhotoBytes) return null;
      if (!verify(
        personKey,
        utf8.encode(canonicalJson(r)),
        base64.decode(signed['sig'] as String),
      )) {
        return null;
      }
      return Profile(
        person: r['person'] as String,
        name: name,
        photo: photo,
        version: version,
      );
    } on Object {
      return null;
    }
  }
}
