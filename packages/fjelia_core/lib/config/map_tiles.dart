/// The map the apps show under routes and courses, in one place so the
/// phone and the computer change provider together. OpenStreetMap's own
/// tiles suit light use by an app that names itself; a busier app moves to
/// a hosted provider (with a topographic style for trails).
const mapTileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// How the apps name themselves to the tile server.
const mapUserAgentPackage = 'de.ebeling-hoppe.fjelia';

/// The credit the tiles require, shown on every map (after a ©).
const mapCredit = 'OpenStreetMap contributors';

/// The maps a route can be shown on.
enum MapStyle {
  /// OpenStreetMap's own map.
  street,

  /// OpenTopoMap: contour lines and hill shading, for trails and climbs.
  topo,
}

/// The tiles of [style].
String mapStyleUrl(MapStyle style) => switch (style) {
  MapStyle.street => mapTileUrl,
  MapStyle.topo => 'https://tile.opentopomap.org/{z}/{x}/{y}.png',
};

/// The credit [style]'s tiles require (after a ©).
String mapStyleCredit(MapStyle style) => switch (style) {
  MapStyle.street => mapCredit,
  MapStyle.topo => 'OpenStreetMap contributors, SRTM · OpenTopoMap (CC-BY-SA)',
};

/// The closest zoom [style] has tiles for.
int mapStyleMaxZoom(MapStyle style) => switch (style) {
  MapStyle.street => 19,
  MapStyle.topo => 17,
};
