import 'package:geolocator/geolocator.dart';

Future<Position> currentBrowserFix(Duration limit) {
  throw UnsupportedError('Browser geolocation is only available on web.');
}
