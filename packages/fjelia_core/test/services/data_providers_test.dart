import 'package:fjelia_core/services/data_providers.dart';
import 'package:fjelia_core/services/source_priority.dart';
import 'dart:math' as math;

import 'package:test/test.dart';

void main() {
  test('keys are lower case, unique, and no alias is a second key', () {
    final seen = <String>{};
    for (final p in dataProviders) {
      for (final k in [p.key, ...p.aliases]) {
        expect(k, k.toLowerCase());
        expect(seen.add(k), isTrue, reason: '$k is listed twice');
      }
    }
  });

  test('every source of the priority lists has a provider and a name', () {
    for (final list in defaultSourcePriorities.values) {
      for (final key in list) {
        expect(dataProviderOf(key), isNotNull, reason: key);
        expect(providerName(key), isNot(key), reason: '$key has no name');
      }
    }
  });

  test('a device has one name under every key it was stored by', () {
    for (final key in ['whoop', 'ownoop', 'noop', 'Ownoop']) {
      expect(providerName(key), 'WHOOP (Bluetooth)');
      expect(canonicalProviderKey(key), 'ownoop');
    }
    for (final key in ['garmin_api', 'garmin', 'garmin_wellness']) {
      expect(providerName(key), 'Garmin');
    }
    for (final key in ['fjelia_ecg', 'polar_h10']) {
      expect(providerName(key), 'Polar H10');
      expect(canonicalProviderKey(key), 'polar_h10');
    }
    expect(providerName('polar'), 'Polar');
    expect(providerName('polar_wellness'), 'Polar');
    expect(canonicalProviderKey('health_connect'), 'apple_health');
    expect(providerName('aktiia'), 'Hilo / Aktiia');
    expect(providerName('hilo_ble'), 'Hilo / Aktiia');
  });

  test('settings lists tell the brand\'s sources apart', () {
    expect(providerListName('aktiia'), 'Hilo');
    expect(providerListName('hilo_ble'), 'Hilo BLE');
    expect(providerListName('garmin_api'), 'Garmin (API)');
    expect(providerListName('coros'), 'COROS');
    expect(providerListName('mywhoosh'), 'MyWhoosh');
  });

  test(
    'an unknown source keeps its stored name and gets the fallback colour',
    () {
      expect(providerName('something_new'), 'something_new');
      expect(providerColor('something_new'), unknownProviderColor);
      expect(dataProviderOf(null), isNull);
      expect(dataProviderOf(''), isNull);
    },
  );

  test('the same device has the same colour under all its keys', () {
    expect(providerColor('whoop'), providerColor('ownoop'));
    expect(providerColor('fjelia_ecg'), providerColor('polar_h10'));
    expect(providerColor('aktiia'), providerColor('hilo_ble'));
  });

  test('every blood pressure type has a named provider and a kind', () {
    for (final (type, source, kind) in [
      ('POD', 'aktiia', 'measured'),
      ('REPORT', 'aktiia', 'measured'),
      ('CUFF', 'aktiia', 'measured'),
      ('OFFLINE', 'hilo_ble', 'derived'),
      ('OWNOOP', 'ownoop', 'derived'),
      ('OMRON', 'omron', 'measured'),
      ('BLE_STANDARD', 'ble_bp_monitor', 'measured'),
      ('MANUAL', 'manual', 'measured'),
    ]) {
      expect(bpSourceOfType(type), source, reason: type);
      expect(bpKindOfType(type), kind, reason: type);
      expect(dataProviderOf(source), isNotNull, reason: source);
    }
    expect(providerName('omron'), 'Omron');
  });

  test('the devices of one night chart stay apart, light and dark', () {
    // OKLab distance ×100 between every pair: at least 15 (the data-viz
    // normal-vision floor), on both surfaces.
    const chart = ['ownoop', 'garmin', 'polar_h10', 'hilo_ble'];
    for (final dark in [false, true]) {
      for (var i = 0; i < chart.length; i++) {
        for (var j = i + 1; j < chart.length; j++) {
          final d = _okLabDistance(
            providerColor(chart[i], dark: dark),
            providerColor(chart[j], dark: dark),
          );
          expect(
            d,
            greaterThanOrEqualTo(15),
            reason: '${chart[i]} / ${chart[j]} ${dark ? 'dark' : 'light'}',
          );
        }
      }
    }
  });
}

double _okLabDistance(int a, int b) {
  List<double> lab(int argb) {
    double lin(int c) {
      final v = c / 255;
      return v <= .04045 ? v / 12.92 : math.pow((v + .055) / 1.055, 2.4) * 1.0;
    }

    final r = lin((argb >> 16) & 0xFF),
        g = lin((argb >> 8) & 0xFF),
        bl = lin(argb & 0xFF);
    double cbrt(double x) => math.pow(x, 1 / 3) * 1.0;
    final l = cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * bl),
        m = cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * bl),
        s = cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * bl);
    return [
      .2104542553 * l + .7936177850 * m - .0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + .4505937099 * s,
      .0259040371 * l + .7827717662 * m - .8086757660 * s,
    ];
  }

  final x = lab(a), y = lab(b);
  return 100 *
      math.sqrt(
        math.pow(x[0] - y[0], 2) +
            math.pow(x[1] - y[1], 2) +
            math.pow(x[2] - y[2], 2),
      );
}
