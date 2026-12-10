import 'dart:convert';

import 'package:fjelia_service_api/fjelia_service_api.dart';
import 'package:test/test.dart';

void main() {
  test('live settings survive a round trip and refuse odd values', () {
    const s = LiveTrackingSettings(
      displayName: 'Anna',
      color: '#2563eb',
      visibility: LiveVisibility.public,
      publishByDefault: true,
      hideEndsM: 500,
      retainDays: 7,
      zones: [PrivacyZone(lat: 52, lng: 9, radiusM: 300, label: 'Home')],
      consented: true,
      profileId: 'p1',
    );
    final back = LiveTrackingSettings.fromJson(
      jsonDecode(jsonEncode(s.toJson())),
    );
    expect(back.toJson(), s.toJson());
    final odd = LiveTrackingSettings.fromJson({
      'retain_days': 3,
      'visibility': 'everyone',
      'hide_ends_m': -5,
      'zones': [
        {'lat': 'x'},
        {'lat': 52, 'lng': 9, 'radius_m': 5},
      ],
    });
    expect(odd.retainDays, 30);
    expect(odd.visibility, LiveVisibility.unlisted);
    expect(odd.hideEndsM, 0);
    expect(odd.zones.single.radiusM, 100);
  });
}
