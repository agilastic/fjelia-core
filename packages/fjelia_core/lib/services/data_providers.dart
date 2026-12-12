/// The one list of data providers: the key each is stored under, the name it
/// is shown by and its colour. Everything that names or colours a source
/// reads it here, so a device is called the same thing everywhere.
library;

/// One data provider (a wearable, a scale, a service).
class DataProvider {
  const DataProvider({
    required this.key,
    required this.name,
    required this.color,
    this.aliases = const [],
    this.listName,
    this.derived = false,
  });

  /// The canonical key, lower case.
  final String key;

  /// The name under a value: "Garmin".
  final String name;

  /// The line colour, as 0xAARRGGBB.
  final int color;

  /// Other keys the same provider has been stored under.
  final List<String> aliases;

  /// The name in a list where several providers of one brand sit together
  /// ("Garmin (API)"); [name] when null.
  final String? listName;

  /// Whether its values are worked out by Fjelia from the device's raw
  /// signal (the strap's pulse, the H10's ECG) rather than reported by it.
  final bool derived;
}

/// The providers, by canonical key.
const dataProviders = <DataProvider>[
  DataProvider(
    key: 'ownoop',
    name: 'Ownoop',
    color: 0xFF7BE0B0,
    aliases: ['whoop', 'noop'],
    derived: true,
  ),
  DataProvider(
    key: 'garmin',
    name: 'Garmin',
    color: 0xFF4FA8FF,
    aliases: ['garmin_api'],
    listName: 'Garmin (API)',
  ),
  DataProvider(
    key: 'polar_h10',
    name: 'Polar H10',
    color: 0xFF00D4A0,
    aliases: ['fjelia_ecg'],
    listName: 'Fjelia · H10',
    derived: true,
  ),
  DataProvider(
    key: 'hilo',
    name: 'Hilo / Aktiia',
    color: 0xFFF26DB8,
    aliases: ['aktiia'],
    listName: 'Hilo',
  ),
  DataProvider(
    key: 'hilo_ble',
    name: 'Hilo / Aktiia',
    color: 0xFFF26DB8,
    listName: 'Hilo BLE',
    derived: true,
  ),
  DataProvider(key: 'coros', name: 'COROS', color: 0xFFFFB13D),
  DataProvider(key: 'polar', name: 'Polar', color: 0xFFFF5A7A),
  DataProvider(key: 'suunto', name: 'Suunto', color: 0xFF9D7BFF),
  DataProvider(key: 'mywhoosh', name: 'MyWhoosh', color: 0xFFE8E8E8),
  DataProvider(
    key: 'renpho',
    name: 'Renpho',
    color: 0xFF3EE0FF,
    listName: 'Renpho Waage',
  ),
  DataProvider(key: 'omron', name: 'Omron', color: 0xFF2F7DE1),
  DataProvider(
    key: 'ble_bp_monitor',
    name: 'BP monitor',
    color: 0xFF8FB8FF,
    listName: 'Bluetooth BP monitor',
  ),
  DataProvider(key: 'manual', name: 'Manual', color: 0xFFB0B0B0),
  DataProvider(
    key: 'apple_health',
    name: 'Apple Health',
    color: 0xFFFF8A4D,
    aliases: ['health_connect'],
  ),
];

/// The colour of a provider without an entry.
const unknownProviderColor = 0xFFC6FF4D;

final _byKey = {
  for (final p in dataProviders) ...{p.key: p, for (final a in p.aliases) a: p},
};

/// The provider stored under [stored] (its key or an alias, in any case);
/// null for an empty or unknown one. Names that merely contain a brand
/// ("garmin_wellness") count as that brand, for keys older versions wrote.
DataProvider? dataProviderOf(String? stored) {
  if (stored == null || stored.isEmpty) return null;
  final s = stored.toLowerCase();
  final exact = _byKey[s];
  if (exact != null) return exact;
  for (final p in dataProviders) {
    if (!p.key.contains('_') && s.contains(p.key)) return p;
  }
  if (s.contains('aktiia')) return _byKey['hilo'];
  if (s.contains('health')) return _byKey['apple_health'];
  return null;
}

/// The key to store a provider under; [stored] itself when it is not known.
String canonicalProviderKey(String stored) =>
    dataProviderOf(stored)?.key ?? stored.toLowerCase();

/// The name to show for [stored]; as stored when the provider is unknown.
String providerName(String stored) => dataProviderOf(stored)?.name ?? stored;

/// The name for [stored] in a settings list.
String providerListName(String stored) {
  final p = dataProviderOf(stored);
  return p == null ? stored : (p.listName ?? p.name);
}

/// The line colour for [stored].
int providerColor(String stored) =>
    dataProviderOf(stored)?.color ?? unknownProviderColor;

/// Whether [stored]'s values are derived by Fjelia from a raw signal.
bool providerDerives(String stored) => dataProviderOf(stored)?.derived ?? false;

/// The provider of a blood pressure reading stored before readings named
/// their source, from its measurement type: the bracelet's readings, reports
/// and cuff calibrations (Hilo / Aktiia), the offline model's estimates from
/// the bracelet's pulse wave (Hilo BLE, derived), an Omron or other
/// Bluetooth monitor, or a reading typed in.
String bpSourceOfType(String type) => switch (type.toUpperCase()) {
  'OFFLINE' => 'hilo_ble',
  'OMRON' => 'omron',
  'BLE_STANDARD' => 'ble_bp_monitor',
  'MANUAL' => 'manual',
  _ => 'aktiia',
};

/// `derived` for a reading Fjelia worked out (the offline estimate),
/// `measured` for every other.
String bpKindOfType(String type) =>
    type.toUpperCase() == 'OFFLINE' ? 'derived' : 'measured';
