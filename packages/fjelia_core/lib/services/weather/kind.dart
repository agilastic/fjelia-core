/// What the sky does, from a WMO weather code: one symbol per kind.
library;

/// What a weather symbol shows.
enum WeatherKind { clear, partly, cloudy, fog, drizzle, rain, snow, thunder }

/// The kind for a WMO weather code; null without a code.
WeatherKind? weatherKindOf(int? code) => switch (code) {
  null => null,
  0 || 1 => WeatherKind.clear,
  2 => WeatherKind.partly,
  3 => WeatherKind.cloudy,
  45 || 48 => WeatherKind.fog,
  >= 51 && <= 57 => WeatherKind.drizzle,
  >= 61 && <= 67 || >= 80 && <= 82 => WeatherKind.rain,
  >= 71 && <= 77 || 85 || 86 => WeatherKind.snow,
  >= 95 => WeatherKind.thunder,
  _ => WeatherKind.cloudy,
};
