import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/fold.dart';

/// A town of the list and how far around its middle (km) a photo still belongs to it
typedef DrimeTown = ({String name, String country, double lat, double lon, double km});

/// [city] is null far away from any town.
typedef DrimePlace = ({String? city, String country});

/// The town and country of a location, looked up on this phone in the iPhone app's list of the world's towns
/// (`assets/places.bin`, made from GeoNames, CC BY 4.0). Nothing is sent anywhere. The nearest town decides the country
/// too, so right at a border it can be the neighbour's.
class DrimePlaceNames {
  /// A town this near (km, from its edge) gives its name, one this near at least its country
  static const _city = 40.0;
  static const _country = 200.0;

  /// The largest radius in the file
  static const _widest = 16.0;
  static const _kmPerDegree = 111.2;

  final Int32List _latitudes;
  final Int32List _longitudes;
  final Uint16List _radii;
  final Uint8List _countries;
  final List<String> _names;

  /// Towns by square degree
  final _cells = HashMap<int, List<int>>();

  DrimePlaceNames._(this._latitudes, this._longitudes, this._radii, this._countries, this._names) {
    for (var i = 0; i < _names.length; i++) {
      (_cells[_cell((_latitudes[i] / 1e5).floor(), (_longitudes[i] / 1e5).floor())] ??= []).add(i);
    }
  }

  factory DrimePlaceNames(Uint8List bytes) {
    if (bytes.length < 8 || ascii.decode(Uint8List.sublistView(bytes, 0, 4), allowInvalid: true) != 'PLC1') {
      throw const FormatException('Not a list of towns');
    }
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(4, Endian.little);
    final longitudes = 8 + 4 * count;
    final radii = longitudes + 4 * count;
    final countries = radii + 2 * count;
    final names = countries + 2 * count;
    return DrimePlaceNames._(
      Int32List.fromList([for (var i = 0; i < count; i++) data.getInt32(8 + 4 * i, Endian.little)]),
      Int32List.fromList([for (var i = 0; i < count; i++) data.getInt32(longitudes + 4 * i, Endian.little)]),
      Uint16List.fromList([for (var i = 0; i < count; i++) data.getUint16(radii + 2 * i, Endian.little)]),
      Uint8List.sublistView(bytes, countries, names),
      utf8.decode(Uint8List.sublistView(bytes, names)).split('\n').take(count).toList(growable: false),
    );
  }

  static int _cell(int latitude, int longitude) => latitude * 360 + (longitude + 180) % 360;

  final _found = HashMap<(double, double), DrimePlace?>();

  /// Null out at sea
  DrimePlace? find(double latitude, double longitude) {
    // (what a file says can be anything)
    if (!(latitude.abs() <= 90 && longitude.abs() <= 180)) {
      return null;
    }
    return _found.putIfAbsent((latitude, longitude), () => _find(latitude, longitude));
  }

  DrimePlace? _find(double latitude, double longitude) {
    if (_nearest(latitude, longitude, _city) case final town?) {
      return (city: _names[town], country: _code(town));
    }
    return switch (_nearest(latitude, longitude, _country)) {
      null => null,
      final town => (city: null, country: _code(town)),
    };
  }

  late final _plain = [for (final name in _names) foldText(name)];

  /// The towns whose name begins like this, the largest first
  Iterable<DrimeTown> startingWith(String plain) {
    final found = [
      for (final (town, name) in _plain.indexed)
        if (name.startsWith(plain)) town,
    ]..sort((a, b) => _radii[b] - _radii[a]);
    return found
        .take(50)
        .map(
          (town) => (
            name: _names[town],
            country: _code(town),
            lat: _latitudes[town] / 1e5,
            lon: _longitudes[town] / 1e5,
            km: max(10, 1.5 * _radii[town] / 100).toDouble(),
          ),
        );
  }

  String _code(int town) {
    final code = String.fromCharCodes(_countries, 2 * town, 2 * town + 2);
    return _countryNames[code] ?? code;
  }

  /// The town whose edge is nearest: a photo in the suburbs belongs to the big city, not to the village beside it.
  int? _nearest(double latitude, double longitude, double limit) {
    final reach = (limit + _widest) / _kmPerDegree;
    // meridians come together towards the poles
    final shrink = max(cos(min(89, latitude.abs() + reach) * pi / 180), 0.02);
    final wide = min(179, reach / shrink);
    final scale = cos(latitude * pi / 180);
    int? best;
    var nearest = limit;
    for (var y = (latitude - reach).floor(); y <= (latitude + reach).floor(); y++) {
      for (var x = (longitude - wide).floor(); x <= (longitude + wide).floor(); x++) {
        for (final town in _cells[_cell(y, x)] ?? const <int>[]) {
          var dx = (_longitudes[town] / 1e5 - longitude).abs();
          if (dx > 180) {
            dx = 360 - dx;
          }
          final dy = _latitudes[town] / 1e5 - latitude;
          final km = _kmPerDegree * sqrt(dx * dx * scale * scale + dy * dy) - _radii[town] / 100;
          if (km <= nearest && (best == null || km < nearest)) {
            best = town;
            nearest = km;
          }
        }
      }
    }
    return best;
  }
}

/// In English, like the names of the towns
const _countryNames = {
  'AD': 'Andorra',
  'AE': 'United Arab Emirates',
  'AF': 'Afghanistan',
  'AG': 'Antigua & Barbuda',
  'AI': 'Anguilla',
  'AL': 'Albania',
  'AM': 'Armenia',
  'AO': 'Angola',
  'AR': 'Argentina',
  'AS': 'American Samoa',
  'AT': 'Austria',
  'AU': 'Australia',
  'AW': 'Aruba',
  'AX': 'Åland Islands',
  'AZ': 'Azerbaijan',
  'BA': 'Bosnia & Herzegovina',
  'BB': 'Barbados',
  'BD': 'Bangladesh',
  'BE': 'Belgium',
  'BF': 'Burkina Faso',
  'BG': 'Bulgaria',
  'BH': 'Bahrain',
  'BI': 'Burundi',
  'BJ': 'Benin',
  'BL': 'St. Barthélemy',
  'BM': 'Bermuda',
  'BN': 'Brunei',
  'BO': 'Bolivia',
  'BQ': 'Caribbean Netherlands',
  'BR': 'Brazil',
  'BS': 'Bahamas',
  'BT': 'Bhutan',
  'BW': 'Botswana',
  'BY': 'Belarus',
  'BZ': 'Belize',
  'CA': 'Canada',
  'CC': 'Cocos (Keeling) Islands',
  'CD': 'Congo - Kinshasa',
  'CF': 'Central African Republic',
  'CG': 'Congo - Brazzaville',
  'CH': 'Switzerland',
  'CI': 'Côte d’Ivoire',
  'CK': 'Cook Islands',
  'CL': 'Chile',
  'CM': 'Cameroon',
  'CN': 'China',
  'CO': 'Colombia',
  'CR': 'Costa Rica',
  'CU': 'Cuba',
  'CV': 'Cape Verde',
  'CW': 'Curaçao',
  'CX': 'Christmas Island',
  'CY': 'Cyprus',
  'CZ': 'Czechia',
  'DE': 'Germany',
  'DJ': 'Djibouti',
  'DK': 'Denmark',
  'DM': 'Dominica',
  'DO': 'Dominican Republic',
  'DZ': 'Algeria',
  'EC': 'Ecuador',
  'EE': 'Estonia',
  'EG': 'Egypt',
  'EH': 'Western Sahara',
  'ER': 'Eritrea',
  'ES': 'Spain',
  'ET': 'Ethiopia',
  'FI': 'Finland',
  'FJ': 'Fiji',
  'FK': 'Falkland Islands',
  'FM': 'Micronesia',
  'FO': 'Faroe Islands',
  'FR': 'France',
  'GA': 'Gabon',
  'GB': 'United Kingdom',
  'GD': 'Grenada',
  'GE': 'Georgia',
  'GF': 'French Guiana',
  'GG': 'Guernsey',
  'GH': 'Ghana',
  'GI': 'Gibraltar',
  'GL': 'Greenland',
  'GM': 'Gambia',
  'GN': 'Guinea',
  'GP': 'Guadeloupe',
  'GQ': 'Equatorial Guinea',
  'GR': 'Greece',
  'GS': 'South Georgia & South Sandwich Islands',
  'GT': 'Guatemala',
  'GU': 'Guam',
  'GW': 'Guinea-Bissau',
  'GY': 'Guyana',
  'HK': 'Hong Kong SAR China',
  'HN': 'Honduras',
  'HR': 'Croatia',
  'HT': 'Haiti',
  'HU': 'Hungary',
  'ID': 'Indonesia',
  'IE': 'Ireland',
  'IL': 'Israel',
  'IM': 'Isle of Man',
  'IN': 'India',
  'IQ': 'Iraq',
  'IR': 'Iran',
  'IS': 'Iceland',
  'IT': 'Italy',
  'JE': 'Jersey',
  'JM': 'Jamaica',
  'JO': 'Jordan',
  'JP': 'Japan',
  'KE': 'Kenya',
  'KG': 'Kyrgyzstan',
  'KH': 'Cambodia',
  'KI': 'Kiribati',
  'KM': 'Comoros',
  'KN': 'St. Kitts & Nevis',
  'KP': 'North Korea',
  'KR': 'South Korea',
  'KW': 'Kuwait',
  'KY': 'Cayman Islands',
  'KZ': 'Kazakhstan',
  'LA': 'Laos',
  'LB': 'Lebanon',
  'LC': 'St. Lucia',
  'LI': 'Liechtenstein',
  'LK': 'Sri Lanka',
  'LR': 'Liberia',
  'LS': 'Lesotho',
  'LT': 'Lithuania',
  'LU': 'Luxembourg',
  'LV': 'Latvia',
  'LY': 'Libya',
  'MA': 'Morocco',
  'MC': 'Monaco',
  'MD': 'Moldova',
  'ME': 'Montenegro',
  'MF': 'St. Martin',
  'MG': 'Madagascar',
  'MH': 'Marshall Islands',
  'MK': 'North Macedonia',
  'ML': 'Mali',
  'MM': 'Myanmar (Burma)',
  'MN': 'Mongolia',
  'MO': 'Macao SAR China',
  'MP': 'Northern Mariana Islands',
  'MQ': 'Martinique',
  'MR': 'Mauritania',
  'MS': 'Montserrat',
  'MT': 'Malta',
  'MU': 'Mauritius',
  'MV': 'Maldives',
  'MW': 'Malawi',
  'MX': 'Mexico',
  'MY': 'Malaysia',
  'MZ': 'Mozambique',
  'NA': 'Namibia',
  'NC': 'New Caledonia',
  'NE': 'Niger',
  'NF': 'Norfolk Island',
  'NG': 'Nigeria',
  'NI': 'Nicaragua',
  'NL': 'Netherlands',
  'NO': 'Norway',
  'NP': 'Nepal',
  'NR': 'Nauru',
  'NU': 'Niue',
  'NZ': 'New Zealand',
  'OM': 'Oman',
  'PA': 'Panama',
  'PE': 'Peru',
  'PF': 'French Polynesia',
  'PG': 'Papua New Guinea',
  'PH': 'Philippines',
  'PK': 'Pakistan',
  'PL': 'Poland',
  'PM': 'St. Pierre & Miquelon',
  'PN': 'Pitcairn Islands',
  'PR': 'Puerto Rico',
  'PS': 'Palestinian Territories',
  'PT': 'Portugal',
  'PW': 'Palau',
  'PY': 'Paraguay',
  'QA': 'Qatar',
  'RE': 'Réunion',
  'RO': 'Romania',
  'RS': 'Serbia',
  'RU': 'Russia',
  'RW': 'Rwanda',
  'SA': 'Saudi Arabia',
  'SB': 'Solomon Islands',
  'SC': 'Seychelles',
  'SD': 'Sudan',
  'SE': 'Sweden',
  'SG': 'Singapore',
  'SH': 'St. Helena',
  'SI': 'Slovenia',
  'SJ': 'Svalbard & Jan Mayen',
  'SK': 'Slovakia',
  'SL': 'Sierra Leone',
  'SM': 'San Marino',
  'SN': 'Senegal',
  'SO': 'Somalia',
  'SR': 'Suriname',
  'SS': 'South Sudan',
  'ST': 'São Tomé & Príncipe',
  'SV': 'El Salvador',
  'SX': 'Sint Maarten',
  'SY': 'Syria',
  'SZ': 'Eswatini',
  'TC': 'Turks & Caicos Islands',
  'TD': 'Chad',
  'TF': 'French Southern Territories',
  'TG': 'Togo',
  'TH': 'Thailand',
  'TJ': 'Tajikistan',
  'TK': 'Tokelau',
  'TL': 'Timor-Leste',
  'TM': 'Turkmenistan',
  'TN': 'Tunisia',
  'TO': 'Tonga',
  'TR': 'Türkiye',
  'TT': 'Trinidad & Tobago',
  'TV': 'Tuvalu',
  'TW': 'Taiwan',
  'TZ': 'Tanzania',
  'UA': 'Ukraine',
  'UG': 'Uganda',
  'US': 'United States',
  'UY': 'Uruguay',
  'UZ': 'Uzbekistan',
  'VA': 'Vatican City',
  'VC': 'St. Vincent & Grenadines',
  'VE': 'Venezuela',
  'VG': 'British Virgin Islands',
  'VI': 'U.S. Virgin Islands',
  'VN': 'Vietnam',
  'VU': 'Vanuatu',
  'WF': 'Wallis & Futuna',
  'WS': 'Samoa',
  'XK': 'Kosovo',
  'YE': 'Yemen',
  'YT': 'Mayotte',
  'ZA': 'South Africa',
  'ZM': 'Zambia',
  'ZW': 'Zimbabwe',
};
