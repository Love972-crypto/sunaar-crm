import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/oauth_url_cleanup_policy.dart';

void main() {
  group('Meta OAuth web URL canonicalization', () {
    test('recovers a Facebook handoff from a stale Social Inbox hash', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/app/social/facebook-connect'
        '?fb_oauth=fb_result_1234567890#/app/social/inbox',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
      );
    });

    test('removes the outer replay query from an already-dual callback', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/app/social/facebook-connect'
        '?fb_oauth=fb_result_1234567890'
        '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
      );
    });

    test('keeps only a validated Facebook callback error code', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/app/social/facebook-connect'
        '?fb_oauth_error=oauth_denied&fb_oauth_message=Access%20was%20denied'
        '#/app/social/inbox',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/facebook-connect?fb_oauth_error=oauth_denied',
      );
    });

    test('routes an Instagram handoff only to Instagram onboarding', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/app/social/instagram-connect'
        '?ig_oauth=ig_result_1234567890#/app/social/inbox',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/instagram-connect?ig_oauth=ig_result_1234567890',
      );
    });

    test('can recover a handoff that exists only in the wrong hash route', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/'
        '#/app/social/inbox?fb_oauth=fb_result_1234567890',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
      );
    });

    test('leaves unrelated URLs untouched and scrubs orphaned messages', () {
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse('https://crm.anvatrix.org/#/app/social/inbox'),
        ),
        isNull,
      );
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/'
            '?fb_oauth_message=message-only#/app/social/inbox',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/inbox',
      );
    });

    test('scrubs mixed-target handoffs across both URL locations', () {
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/'
            '?fb_oauth=fb_result_1234567890&ig_oauth=ig_result_1234567890'
            '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/facebook-connect',
      );
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/?fb_oauth=fb_result_1234567890'
            '#/app/social/instagram-connect?ig_oauth=ig_result_1234567890',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/instagram-connect',
      );
    });

    test('rejects malformed, wrong-target, and oversized result IDs', () {
      final oversizedResult = 'fb_${List.filled(126, 'a').join()}';
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/'
            '?fb_oauth=ig_result_1234567890#/app/social/inbox',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/inbox',
      );
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/'
            '?fb_oauth=fb_result%20with%20spaces#/app/social/inbox',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/inbox',
      );
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/?fb_oauth=$oversizedResult'
            '#/app/social/inbox',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/inbox',
      );
    });

    test('scrubs duplicate parameters and unknown callback errors', () {
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/'
            '?fb_oauth=fb_result_1234567890'
            '&fb_oauth=fb_result_0987654321'
            '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/facebook-connect',
      );
      expect(
        canonicalMetaOauthCallbackUri(
          Uri.parse(
            'https://crm.anvatrix.org/?fb_oauth_error=forged_error'
            '#/app/social/facebook-connect?fb_oauth_error=forged_error',
          ),
        ).toString(),
        'https://crm.anvatrix.org/#/app/social/facebook-connect',
      );
    });

    test('drops unrelated redirect-like values and untrusted messages', () {
      final current = Uri.parse(
        'https://crm.anvatrix.org/app/social/facebook-connect'
        '?fb_oauth=fb_result_1234567890'
        '&fb_oauth_message=Forged%0Amultiline%20message'
        '&next=https%3A%2F%2Fevil.example'
        '#/app/social/inbox',
      );

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/'
        '#/app/social/facebook-connect?fb_oauth=fb_result_1234567890',
      );
    });

    test('retains the legacy Facebook fragment cleanup', () {
      final current = Uri.parse('https://crm.anvatrix.org/app?keep=value#_=_');

      expect(
        canonicalMetaOauthCallbackUri(current).toString(),
        'https://crm.anvatrix.org/app?keep=value',
      );
    });
  });
}
