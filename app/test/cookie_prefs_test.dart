import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/cookie_prefs_service.dart';

/// Day-44 T4 — the cookie-banner choice is tested via the SERVICE (the banner widget
/// itself is `kIsWeb`-gated, so it renders nothing under `flutter test`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CookiePrefsService.instance.debugReset();
  });

  test('starts undecided, then decided + persisted after accept', () async {
    await CookiePrefsService.instance.init();
    expect(CookiePrefsService.instance.decided, isFalse);

    await CookiePrefsService.instance.accept();
    expect(CookiePrefsService.instance.decided, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('anvatrix.cookie_consent_decided'), isTrue);
  });

  test(
    'a saved decision is restored on init (banner never re-shows)',
    () async {
      SharedPreferences.setMockInitialValues({
        'anvatrix.cookie_consent_decided': true,
      });
      CookiePrefsService.instance.debugReset();
      await CookiePrefsService.instance.init();
      expect(CookiePrefsService.instance.decided, isTrue);
    },
  );

  test('analyticsAllowed stays FALSE — dormant hook, no fake toggle', () async {
    await CookiePrefsService.instance.init();
    await CookiePrefsService.instance.accept();
    expect(CookiePrefsService.instance.analyticsAllowed, isFalse);
  });

  test('accept notifies listeners exactly once (idempotent)', () async {
    await CookiePrefsService.instance.init();
    var notifications = 0;
    void listener() => notifications++;
    CookiePrefsService.instance.addListener(listener);
    await CookiePrefsService.instance.accept();
    await CookiePrefsService.instance
        .accept(); // already decided → no second notify
    CookiePrefsService.instance.removeListener(listener);
    expect(notifications, 1);
  });
}
