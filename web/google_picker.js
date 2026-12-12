// ============================================================================
// Anvatrix — Google Sheets PICKER glue (the no-CASA sheet chooser).
//
// WHY: listing a user's sheets server-side needs the RESTRICTED drive.metadata.readonly
// scope → Google CASA (annual paid security assessment). The Google Picker instead lets
// the user choose a sheet in Google's OWN UI and grants the app per-file access via the
// NON-restricted `drive.file` scope → NO CASA. The backend keeps syncing with its
// server-side spreadsheets.readonly token (never exposed here).
//
// Exposes one global: window.anvatrixPickSheet({clientId, apiKey}) → Promise that resolves
// to { id, name, url } for the chosen spreadsheet, or null if the user cancels.
//
// Loads on top of two Google scripts added in index.html:
//   https://apis.google.com/js/api.js        (gapi → the Picker)
//   https://accounts.google.com/gsi/client   (GIS → the drive.file access token)
// ============================================================================
(function () {
  'use strict';

  var pickerLoaded = false;

  // gapi.load('picker') once; the Picker library is then on window.google.picker.
  function loadPicker() {
    return new Promise(function (resolve, reject) {
      if (pickerLoaded) return resolve();
      if (!window.gapi || !window.gapi.load) return reject(new Error('gapi_not_loaded'));
      window.gapi.load('picker', {
        callback: function () { pickerLoaded = true; resolve(); },
        onerror: function () { reject(new Error('picker_load_failed')); },
      });
    });
  }

  // GIS token client → a short-lived drive.file access token (browser-only; never persisted).
  // prompt:'' lets Google skip the consent UI once the user has granted it before.
  function getDriveFileToken(clientId) {
    return new Promise(function (resolve, reject) {
      var g = window.google;
      if (!g || !g.accounts || !g.accounts.oauth2) return reject(new Error('gis_not_loaded'));
      var client = g.accounts.oauth2.initTokenClient({
        client_id: clientId,
        scope: 'https://www.googleapis.com/auth/drive.file',
        callback: function (resp) {
          if (resp && resp.access_token) resolve(resp.access_token);
          else reject(new Error((resp && resp.error) || 'token_failed'));
        },
        error_callback: function (err) { reject(new Error((err && err.type) || 'token_error')); },
      });
      client.requestAccessToken({ prompt: '' });
    });
  }

  function openPicker(token, apiKey) {
    return new Promise(function (resolve, reject) {
      var p = window.google && window.google.picker;
      if (!p) return reject(new Error('picker_unavailable'));
      // Show ONLY the user's own spreadsheets (not folders, not shared-with-me clutter).
      var view = new p.DocsView(p.ViewId.SPREADSHEETS)
        .setIncludeFolders(false)
        .setSelectFolderEnabled(false)
        .setOwnedByMe(true)
        .setMode(p.DocsViewMode.LIST);
      var picker = new p.PickerBuilder()
        .addView(view)
        .setOAuthToken(token)
        .setDeveloperKey(apiKey)
        .setTitle('Choose a Google Sheet')
        .setCallback(function (data) {
          var action = data[p.Response.ACTION];
          if (action === p.Action.PICKED) {
            var doc = (data[p.Response.DOCUMENTS] || [])[0] || {};
            var id = doc[p.Document.ID];
            resolve(id ? {
              id: id,
              name: doc[p.Document.NAME] || '',
              url: doc[p.Document.URL] || ('https://docs.google.com/spreadsheets/d/' + id + '/edit'),
            } : null);
          } else if (action === p.Action.CANCEL) {
            resolve(null);
          }
        })
        .build();
      picker.setVisible(true);
    });
  }

  // Public entry point — called from Dart (google_picker_web.dart).
  window.anvatrixPickSheet = function (opts) {
    opts = opts || {};
    if (!opts.clientId) return Promise.reject(new Error('missing_client_id'));
    if (!opts.apiKey) return Promise.reject(new Error('missing_api_key'));
    return loadPicker()
      .then(function () { return getDriveFileToken(opts.clientId); })
      .then(function (token) { return openPicker(token, opts.apiKey); });
  };
})();
