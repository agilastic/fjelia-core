import 'package:fjelia_core/config/map_tiles.dart';
import 'package:test/test.dart';

void main() {
  test('each map style has its tiles, credit and closest zoom', () {
    expect(mapStyleUrl(MapStyle.street), mapTileUrl);
    expect(mapStyleUrl(MapStyle.topo), contains('opentopomap'));
    expect(mapStyleCredit(MapStyle.topo), contains('OpenTopoMap'));
    expect(mapStyleMaxZoom(MapStyle.topo), 17);
    for (final s in MapStyle.values) {
      expect(
        mapStyleUrl(s),
        allOf(contains('{z}'), contains('{x}'), contains('{y}')),
      );
    }
  });
}
