import 'package:fjelia_core/services/data_providers.dart';
import 'package:fjelia_core/services/source_priority.dart';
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
      expect(providerName(key), 'Ownoop');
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
}
