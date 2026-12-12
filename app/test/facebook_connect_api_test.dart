import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/facebook_connect_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'Facebook and Instagram use independent status and mutation endpoints',
    () async {
      final client = ApiClient(AppState());
      final requests = <({String method, String path, Object? data})>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add((
              method: options.method,
              path: options.path,
              data: options.data,
            ));
            final data = options.path.endsWith('/oauth/start')
                ? <String, dynamic>{
                    'auth_url': 'https://www.facebook.com/dialog/oauth',
                    'redirect_uri': 'https://crmapi.test/callback',
                    'expires_in': 600,
                    'using_business_login': true,
                  }
                : options.path.startsWith('/v1/social/instagram')
                ? <String, dynamic>{
                    'instagram': <String, dynamic>{
                      'connected': true,
                      'status': 'active',
                      'business_id': 'ig-123',
                      'username': 'separate_brand',
                      'connection_method': 'instagram_business',
                      'requires_facebook_page': false,
                      'meta_app_configured': true,
                      'encryption_ready': true,
                      'business_login_configured': true,
                      'instagram_business_login_configured': true,
                      'facebook_page_login_configured': true,
                    },
                  }
                : <String, dynamic>{
                    'facebook': <String, dynamic>{
                      'connected': false,
                      'status': null,
                      'page_id': null,
                      'page_token_set': false,
                      'webhook_url': null,
                      'meta_app_configured': true,
                      'encryption_ready': true,
                    },
                  };
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      );

      final api = FacebookConnectApi(client);
      await api.get();
      final instagram = await api.getInstagram();
      await api.startOAuth();
      await api.startInstagramOAuth(
        loginMethod: InstagramConnectionMethod.instagramBusiness,
      );
      await api.startInstagramOAuth(
        loginMethod: InstagramConnectionMethod.facebookPage,
      );
      await api.completeOAuth(resultId: 'facebook-result-0001');
      final instagramCompletion = await api.completeInstagramOAuth(
        resultId: 'instagram-result-0001',
      );
      await api.disconnect();
      final disconnectedInstagram = await api.disconnectInstagram();
      await api.retryFailedDeliveries();
      await api.retryFailedInstagramDeliveries();

      expect(instagram.connected, false);
      expect(instagram.metaAppConfigured, true);
      expect(instagram.encryptionReady, true);
      expect(instagram.instagramBusinessLoginConfigured, true);
      expect(instagram.instagram?.connected, true);
      expect(instagram.instagram?.username, 'separate_brand');
      expect(instagram.instagram?.businessLoginConfigured, true);
      expect(
        instagram.instagram?.connectionMethod,
        InstagramConnectionMethod.instagramBusiness,
      );
      expect(instagram.instagram?.requiresFacebookPage, false);
      expect(instagram.instagram?.instagramBusinessLoginConfigured, true);
      expect(instagram.instagram?.facebookPageLoginConfigured, true);
      expect(instagramCompletion.connection?.instagram?.connected, true);
      expect(disconnectedInstagram.instagram?.connected, true);

      expect(requests, hasLength(11));
      expect(requests[0].method, 'GET');
      expect(requests[0].path, '/v1/social/facebook');
      expect(requests[1].method, 'GET');
      expect(requests[1].path, '/v1/social/instagram');
      expect(requests[2].path, '/v1/social/facebook/oauth/start');
      expect(requests[2].data, isNot(containsPair('platform', anything)));
      expect(requests[3].path, '/v1/social/instagram/oauth/start');
      expect(requests[3].data, isNot(containsPair('platform', anything)));
      expect(requests[3].data, {'login_method': 'instagram_business'});
      expect(requests[4].path, '/v1/social/instagram/oauth/start');
      expect(requests[4].data, {'login_method': 'facebook_page'});
      expect(requests[5].path, '/v1/social/facebook/oauth/complete');
      expect(requests[5].data, {'result_id': 'facebook-result-0001'});
      expect(requests[6].path, '/v1/social/instagram/oauth/complete');
      expect(requests[6].data, {'result_id': 'instagram-result-0001'});
      expect(requests[7].method, 'DELETE');
      expect(requests[7].path, '/v1/social/facebook');
      expect(requests[8].method, 'DELETE');
      expect(requests[8].path, '/v1/social/instagram');
      expect(requests[9].path, '/v1/social/facebook/retry-failed');
      expect(requests[9].data, isNot(containsPair('platform', anything)));
      expect(requests[10].path, '/v1/social/instagram/retry-failed');
      expect(requests[10].data, isNot(containsPair('platform', anything)));
    },
  );

  test('Instagram method parsing stays backward compatible and page-safe', () {
    final direct = FbConnection.fromInstagramResponse({
      'instagram': {
        'connected': true,
        'status': 'active',
        'business_id': 'ig-direct',
        'connection_method': 'instagram_business',
        'requires_facebook_page': false,
        'business_login_configured': true,
        'instagram_business_login_configured': true,
        'facebook_page_login_configured': false,
        'production_ready': true,
      },
    }).instagram!;
    final legacy = FbConnection.fromInstagramResponse({
      'instagram': {
        'connected': true,
        'status': 'active',
        'business_id': 'ig-legacy',
        'business_login_configured': true,
        'production_ready': true,
      },
    }).instagram!;
    final directCompletion = FbOAuthComplete.fromJson({
      'needs_page_selection': false,
      'pages': const <Object>[],
      'instagram': {
        'connected': true,
        'status': 'active',
        'business_id': 'ig-direct',
        'connection_method': 'instagram_business',
        'requires_facebook_page': false,
        'business_login_configured': true,
        'instagram_business_login_configured': true,
      },
    });

    expect(
      direct.connectionMethod,
      InstagramConnectionMethod.instagramBusiness,
    );
    expect(direct.requiresFacebookPage, isFalse);
    expect(direct.activeLoginMethodConfigured, isTrue);
    expect(direct.publicClientReady, isTrue);
    expect(legacy.connectionMethod, InstagramConnectionMethod.facebookPage);
    expect(legacy.requiresFacebookPage, isTrue);
    expect(
      legacy.isLoginMethodConfigured(
        InstagramConnectionMethod.instagramBusiness,
      ),
      isFalse,
    );
    expect(
      legacy.isLoginMethodConfigured(InstagramConnectionMethod.facebookPage),
      isTrue,
    );
    expect(directCompletion.needsPageSelection, isFalse);
    expect(directCompletion.pages, isEmpty);
    expect(
      directCompletion.connection?.instagram?.connectionMethod,
      InstagramConnectionMethod.instagramBusiness,
    );
  });
}
