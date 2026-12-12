import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// WEB connector — uses the browser's native EventSource (proper streaming on
/// web; a plain http request would buffer). EventSource can't set headers, so
/// the access token rides in `?token=` (the endpoint folds it into the auth
/// header). Our server tags events `event: change`, so we listen for that.
/// On any error we close the stream so the service reconnects with backoff
/// (uniform with the mobile path), rather than relying on EventSource's own
/// retry.
Stream<String> connectRealtime(String baseUrl, String token) {
  final controller = StreamController<String>();
  final url = '$baseUrl/v1/events?token=${Uri.encodeQueryComponent(token)}';
  final src = web.EventSource(url);

  void onChange(web.Event event) {
    final data = (event as web.MessageEvent).data;
    if (data != null && data.isA<JSString>()) {
      controller.add((data as JSString).toDart);
    }
  }

  void onError(web.Event event) {
    if (!controller.isClosed) controller.close();
  }

  final changeListener = onChange.toJS;
  final errorListener = onError.toJS;
  src.addEventListener('change', changeListener);
  src.addEventListener('error', errorListener);

  controller.onCancel = () {
    src.removeEventListener('change', changeListener);
    src.removeEventListener('error', errorListener);
    src.close();
  };
  return controller.stream;
}
