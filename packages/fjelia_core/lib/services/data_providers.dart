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
    required this.darkColor,
    this.aliases = const [],
    this.listName,
    this.derived = false,
  });

  /// The canonical key, lower case.
  final String key;

  /// The name under a value: "Garmin".
  final String name;

  /// The line colour on a light surface, as 0xAARRGGBB, and on a dark one.
  /// The devices that share a chart (the strap, Garmin, the H10, Hilo) get
  /// hues that stay apart for colour-blind eyes too (OKLab, all pairs, both
  /// surfaces, checked with the data-viz palette validator).
  final int color, darkColor;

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
    // Stored as 'ownoop' (and 'whoop', 'noop' before): the key stays, only
    // the name is the integration's (22 Dec 2026).
    key: 'ownoop',
    name: 'WHOOP (Bluetooth)',
    listName: 'Bluetooth import for WHOOP bands (unofficial)',
    color: 0xFF008300,
    darkColor: 0xFF008300,
    aliases: ['whoop', 'noop'],
    derived: true,
  ),
  DataProvider(
    key: 'garmin',
    name: 'Garmin',
    color: 0xFF2A78D6,
    darkColor: 0xFF3987E5,
    aliases: ['garmin_api'],
    listName: 'Garmin (API)',
  ),
  DataProvider(
    key: 'polar_h10',
    name: 'Polar H10',
    color: 0xFFE87BA4,
    darkColor: 0xFFD55181,
    aliases: ['fjelia_ecg'],
    listName: 'Fjelia · H10',
    derived: true,
  ),
  DataProvider(
    key: 'hilo',
    name: 'Hilo / Aktiia',
    color: 0xFFEDA100,
    darkColor: 0xFFC98500,
    aliases: ['aktiia'],
    listName: 'Hilo',
  ),
  DataProvider(
    key: 'hilo_ble',
    name: 'Hilo / Aktiia',
    color: 0xFFEDA100,
    darkColor: 0xFFC98500,
    listName: 'Hilo BLE',
    derived: true,
  ),
  DataProvider(
    key: 'coros',
    name: 'COROS',
    color: 0xFFEB6834,
    darkColor: 0xFFD95926,
  ),
  DataProvider(
    key: 'polar',
    name: 'Polar',
    color: 0xFF6250D6,
    darkColor: 0xFF9085E9,
  ),
  DataProvider(
    key: 'suunto',
    name: 'Suunto',
    color: 0xFF1BAF7A,
    darkColor: 0xFF199E70,
  ),
  DataProvider(
    key: 'mywhoosh',
    name: 'MyWhoosh',
    color: 0xFFEB6834,
    darkColor: 0xFFD95926,
  ),
  DataProvider(
    key: 'renpho',
    name: 'Renpho',
    color: 0xFF1BAF7A,
    darkColor: 0xFF199E70,
    listName: 'Renpho Waage',
  ),
  DataProvider(
    key: 'omron',
    name: 'Omron',
    color: 0xFF6250D6,
    darkColor: 0xFF9085E9,
  ),
  DataProvider(
    key: 'ble_bp_monitor',
    name: 'BP monitor',
    color: 0xFFE34948,
    darkColor: 0xFFE66767,
    listName: 'Bluetooth BP monitor',
  ),
  DataProvider(
    key: 'manual',
    name: 'Manual',
    color: 0xFF6B6B6B,
    darkColor: 0xFFA0A0A0,
  ),
  DataProvider(
    key: 'apple_health',
    name: 'Apple Health',
    color: 0xFFE34948,
    darkColor: 0xFFE66767,
    aliases: ['health_connect'],
  ),
];

/// The colour of a provider without an entry, on a light and a dark surface.
const unknownProviderColor = 0xFF6B6B6B;
const unknownProviderDarkColor = 0xFFA0A0A0;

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

/// The line colour for [stored], on a [dark] surface or a light one.
int providerColor(String stored, {bool dark = false}) {
  final p = dataProviderOf(stored);
  if (p == null) return dark ? unknownProviderDarkColor : unknownProviderColor;
  return dark ? p.darkColor : p.color;
}

/// Whether [stored]'s values are derived by Fjelia from a raw signal.
bool providerDerives(String stored) => dataProviderOf(stored)?.derived ?? false;

/// The provider of a blood pressure reading stored before readings named
/// their source, from its measurement type: the bracelet's readings, reports
/// and cuff calibrations (Hilo / Aktiia), the offline model's estimates from
/// the bracelet's pulse wave (Hilo BLE, derived), an Omron or other
/// Bluetooth monitor, or a reading typed in.
String bpSourceOfType(String type) => switch (type.toUpperCase()) {
  'OFFLINE' => 'hilo_ble',
  'OWNOOP' => 'ownoop',
  'OMRON' => 'omron',
  'BLE_STANDARD' => 'ble_bp_monitor',
  'MANUAL' => 'manual',
  _ => 'aktiia',
};

/// `derived` for a reading Fjelia worked out (the Hilo offline estimate,
/// the Btwop strap's), `measured` for every other.
String bpKindOfType(String type) =>
    const {'OFFLINE', 'OWNOOP'}.contains(type.toUpperCase())
    ? 'derived'
    : 'measured';
