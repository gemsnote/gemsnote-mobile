import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A single explicit preview grant. Never uses the authenticated API client,
/// cookies, redirects, disk cache or the account's image download outbox.
class ExternalImageAccess {
  const ExternalImageAccess({
    required this.server,
    required this.identity,
    required this.validate,
  });
  final Uri server;
  final String identity;
  final Future<void> Function() validate;

  Uri? target(Uri uri) {
    if (!uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.toString().length > 4096) {
      return null;
    }
    final resolved = server.resolveUri(uri);
    if (!{'http', 'https'}.contains(resolved.scheme) ||
        resolved.host.isEmpty ||
        resolved.origin == server.origin) {
      return null;
    }
    return resolved;
  }
}

class ExternalNoteImageDownload {
  HttpClient? _client;
  bool _closed = false;
  void close() {
    _closed = true;
    _client?.close(force: true);
  }

  Future<Uint8List> load(ExternalImageAccess access, Uri uri) =>
      _load(access, uri).timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          close();
          throw const FormatException('externalImageUnavailable');
        },
      );

  Future<Uint8List> _load(ExternalImageAccess access, Uri uri) async {
    if (_closed || _client != null || access.target(uri) == null) {
      throw const FormatException('externalImageUnavailable');
    }
    await access.validate();
    if (_closed) throw const FormatException('externalImageUnavailable');
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(access.target(uri)!);
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'image/png,image/jpeg,image/gif,image/webp,image/bmp',
      );
      final response = await request.close();
      const limit = 8 * 1024 * 1024;
      if (response.statusCode != 200 ||
          response.contentLength > limit ||
          !{
            'image/png',
            'image/jpeg',
            'image/gif',
            'image/webp',
            'image/bmp',
          }.contains(response.headers.contentType?.mimeType)) {
        throw const FormatException('externalImageUnavailable');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (_closed || bytes.length + chunk.length > limit) {
          throw const FormatException('externalImageUnavailable');
        }
        bytes.add(chunk);
      }
      final data = bytes.takeBytes();
      // Inspect the raster before passing it to a widget. SVG/HTML are never
      // accepted, even when a server labels them as an image.
      if (!_raster(data)) {
        throw const FormatException('externalImageUnavailable');
      }
      ui.ImmutableBuffer? buffer;
      ui.ImageDescriptor? descriptor;
      try {
        buffer = await ui.ImmutableBuffer.fromUint8List(data);
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        if (descriptor.width > 4096 ||
            descriptor.height > 4096 ||
            descriptor.width * descriptor.height > 16000000) {
          throw const FormatException('externalImageUnavailable');
        }
      } finally {
        descriptor?.dispose();
        buffer?.dispose();
      }
      await access.validate();
      if (_closed) throw const FormatException('externalImageUnavailable');
      return data;
    } finally {
      client.close(force: true);
    }
  }

  static bool _raster(Uint8List b) {
    bool prefix(List<int> value) =>
        b.length >= value.length &&
        List.generate(value.length, (i) => b[i] == value[i]).every((v) => v);
    return prefix([137, 80, 78, 71, 13, 10, 26, 10]) ||
        prefix([255, 216, 255]) ||
        prefix([71, 73, 70, 56, 55, 97]) ||
        prefix([71, 73, 70, 56, 57, 97]) ||
        prefix([66, 77]) ||
        (b.length >= 12 &&
            prefix([82, 73, 70, 70]) &&
            b[8] == 87 &&
            b[9] == 69 &&
            b[10] == 66 &&
            b[11] == 80);
  }
}
