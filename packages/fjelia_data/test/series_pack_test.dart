import 'dart:convert';

import 'package:fjelia_data/series_pack.dart';
import 'package:test/test.dart';

void main() {
  test('samples come back with the same fields and values, much smaller', () {
    final rows = [
      for (var t = 0; t < 3600; t++)
        {
          't': t,
          'hr': 120 + t % 30,
          'w': t.isEven ? 210.5 : 198.0,
          if (t % 5 == 0) 'cad': 88.0,
          if (t == 7) 'speed': null,
        },
    ];
    final json = jsonEncode(rows);
    final packed = packSeries(json);
    expect(isPackedSeries(packed), isTrue);
    expect(packed.length, lessThan(json.length ~/ 6));
    expect(jsonDecode(unpackSeries(packed)), rows);
    // A field a row lacks stays missing; a null it has stays.
    final back = (jsonDecode(unpackSeries(packed)) as List).cast<Map>();
    expect(back[1].containsKey('cad'), isFalse);
    expect(back[7].containsKey('speed'), isTrue);
  });

  test('anything else is zipped as it is; old JSON is read as it is', () {
    const route = '{"type":"route","points":[[52.1,9.7],[52.2,9.8]]}';
    expect(unpackSeries(packSeries(route)), route);
    expect(unpackSeries(packSeries('not json')), 'not json');
    expect(unpackSeries(packSeries('[]')), '[]');
    expect(unpackSeries(route), route);
    // Packing twice changes nothing.
    final once = packSeries(route);
    expect(packSeries(once), once);
  });
}
