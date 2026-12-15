import 'package:http/http.dart' as http;

import 'offline_upload_models.dart';

/// Form fields copied from a request, with login values swapped for
/// placeholders that are filled with the current login at send time.
Map<String, String> offlineFieldsFrom(
  Map<String, String> fields, {
  String? apiToken,
  String? userId,
}) {
  final out = <String, String>{};
  fields.forEach((k, v) {
    final lk = k.toLowerCase();
    if ((lk == 'api_token' || lk == 'apitoken') && v.trim().isNotEmpty) {
      out[k] = kOfflineTokenPlaceholder;
    } else if (lk == 'user_id' &&
        userId != null &&
        userId.isNotEmpty &&
        v.trim() == userId.trim()) {
      out[k] = kOfflineUserPlaceholder;
    } else {
      out[k] = v;
    }
  });
  return out;
}

/// Headers copied from a request, with login values swapped for placeholders.
Map<String, String> offlineHeadersFrom(Map<String, String> headers) {
  final out = <String, String>{};
  headers.forEach((k, v) {
    final lk = k.toLowerCase();
    if (lk == 'x-api-token' || lk == 'authorization' || lk == 'cookie') {
      // Re-added at send time from the current login where the original
      // request carried them. Cookies are not stored.
      if (lk == 'x-api-token') out[k] = kOfflineTokenPlaceholder;
      if (lk == 'authorization') out[k] = 'Bearer ' + kOfflineTokenPlaceholder;
      return;
    }
    out[k] = v;
  });
  return out;
}

/// URL with any api_token query value swapped for the placeholder.
String offlineUrlFrom(Uri url) {
  if (!url.queryParameters.containsKey('api_token')) return url.toString();
  final q = Map<String, String>.from(url.queryParameters);
  q['api_token'] = kOfflineTokenPlaceholder;
  final base = url.replace(queryParameters: {}).toString().replaceAll('?', '');
  final query = q.entries
      .map((e) => e.key == 'api_token'
          ? 'api_token=' + kOfflineTokenPlaceholder
          : Uri.encodeQueryComponent(e.key) + '=' + Uri.encodeQueryComponent(e.value))
      .join('&');
  return base + '?' + query;
}

/// Builds a multipart step from a request that was already prepared, plus the
/// local file paths in the same order as [request].files.
OfflineStep offlineMultipartStep(
  http.MultipartRequest request,
  List<OfflineFileSource> sources, {
  String success = '2xx_not_false',
  String? clientIdField = 'client_upload_id',
  String? userId,
  int timeoutSeconds = 180,
}) {
  return OfflineStep(
    encoding: 'multipart',
    method: request.method,
    url: offlineUrlFrom(request.url),
    fields: offlineFieldsFrom(request.fields, userId: userId),
    headers: offlineHeadersFrom(request.headers),
    files: [
      for (var i = 0; i < sources.length; i++)
        OfflineFilePart(
          field: i < request.files.length ? request.files[i].field : sources[i].field,
          path: sources[i].path,
          filename: sources[i].filename,
          contentType: sources[i].contentType,
        ),
    ],
    success: success,
    clientIdField: clientIdField,
    timeoutSeconds: timeoutSeconds,
  );
}

class OfflineFileSource {
  const OfflineFileSource(this.path, {this.field = 'files', this.filename, this.contentType});
  final String path;
  final String field;
  final String? filename;
  final String? contentType;
}
