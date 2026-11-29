import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/services/external_note_image.dart';
import 'package:gemsnote/ui/external_note_image.dart';
import 'package:gemsnote/ui/markdown_note_body.dart';
import 'package:gemsnote/ui/safe_html_note_body.dart';
import 'package:gemsnote/ui/note_reader_page.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:webview_flutter/webview_flutter.dart';

// A fresh override delegates to dart:io instead of Flutter's global HTTP mock.
class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final serverOrigin = Uri.parse('https://notes.example.test/');
  ExternalImageAccess access({Future<void> Function()? validate}) =>
      ExternalImageAccess(
        server: serverOrigin,
        identity: 'account/note/1',
        validate: validate ?? () async {},
      );
  test('permission targets only explicit external HTTP(S) images', () {
    for (final target in [
      '/api2/must-not-call',
      'https://notes.example.test:443/api2/user/info',
      'file:///private/photo.png',
      'data:image/svg+xml,<svg/>',
      'https://user:secret@outside.test/a',
      'javascript:alert(1)',
      'https://outside.test/a#private',
      '/a?url=https://outside.test/a',
    ]) {
      expect(access().target(Uri.parse(target)), isNull, reason: target);
    }
    expect(
      access().target(Uri.parse('//outside.test/image'))?.toString(),
      'https://outside.test/image',
    );
    expect(
      access().target(Uri.parse('https://outside.test/image'))?.host,
      'outside.test',
    );
  });

  test(
    'real raster download has no account headers and never follows a redirect',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final trap = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final hits = <String>[];
        final png = File('assets/images/gemsnote_s.png').readAsBytesSync();
        trap.listen((request) async {
          hits.add(request.uri.path);
          expect(request.headers.value('authorization'), isNull);
          expect(request.headers.value('cookie'), isNull);
          expect(request.headers.value('referer'), isNull);
          if (request.uri.path == '/redirect') {
            request.response.statusCode = 302;
            request.response.headers.set('location', '/secret');
          } else {
            request.response.headers.contentType = ContentType('image', 'png');
            if (request.uri.path == '/svg') {
              request.response.write(
                '<svg xmlns="http://www.w3.org/2000/svg"/>',
              );
            } else if (request.uri.path == '/large') {
              request.response.contentLength = 9 * 1024 * 1024;
              request.response.add(List.filled(9 * 1024 * 1024, 0));
            } else {
              request.response.add(png);
            }
          }
          try {
            await request.response.close();
          } on SocketException {
            /* rejected payload */
          }
        });
        Uri uri(String path) => Uri.parse('http://127.0.0.1:${trap.port}$path');
        try {
          expect(
            await ExternalNoteImageDownload().load(access(), uri('/image')),
            png,
          );
          for (final path in ['/redirect', '/svg', '/large']) {
            await expectLater(
              ExternalNoteImageDownload().load(access(), uri(path)),
              throwsA(anything),
            );
          }
          expect(hits, ['/image', '/redirect', '/svg', '/large']);
        } finally {
          await trap.close(force: true);
        }
      }, _RealHttp());
    },
  );

  test(
    'account changes discard bytes; closing cancels a waiting request',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final trap = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var active = true;
        final waiting = Completer<void>();
        trap.listen((request) async {
          if (request.uri.path == '/wait') {
            waiting.complete();
            return;
          }
          active = false;
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(
            File('assets/images/gemsnote_s.png').readAsBytesSync(),
          );
          await request.response.close();
        });
        final bound = access(
          validate: () async {
            if (!active) throw StateError('old account');
          },
        );
        try {
          final origin = 'http://127.0.0.1:${trap.port}';
          await expectLater(
            ExternalNoteImageDownload().load(bound, Uri.parse('$origin/image')),
            throwsStateError,
          );
          active = true;
          final download = ExternalNoteImageDownload();
          final result = download.load(bound, Uri.parse('$origin/wait'));
          final done = expectLater(result, throwsA(anything));
          await waiting.future.timeout(const Duration(seconds: 3));
          download.close();
          await done;
        } finally {
          await trap.close(force: true);
        }
      }, _RealHttp());
    },
  );

  for (final markdown in [true, false]) {
    testWidgets(
      '${markdown ? 'Markdown' : 'HTML'} never requests images until an explicit confirmation',
      (tester) async {
        var validations = 0;
        final bound = access(
          validate: () async {
            validations++;
          },
        );
        final content = markdown
            ? '![outside](https://outside.test/image)'
            : '<p style="background:url(https://outside.test/css)">body</p><img src="https://outside.test/image"><iframe src="https://outside.test/frame"></iframe>';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: markdown
                  ? MarkdownNoteBody(content: content, externalImages: bound)
                  : SafeHtmlNoteBody(content: content, externalImages: bound),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(validations, 0);
        expect(find.byType(Image), findsNothing);
        await tester.tap(find.text('加载这张外部图片'));
        await tester.pumpAndSettle();
        expect(validations, 1);
        expect(find.textContaining('https://outside.test'), findsWidgets);
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(validations, 1);
        expect(find.byType(Image), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
      },
    );
  }
  testWidgets(
    'an account change while confirming never starts an external request',
    (tester) async {
      var active = true;
      final bound = access(
        validate: () async {
          if (!active) throw StateError('switched');
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExternalNoteImage(
              access: bound,
              uri: Uri.parse('https://outside.test/image'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('加载这张外部图片'));
      await tester.pumpAndSettle();
      active = false;
      await tester.tap(find.widgetWithText(FilledButton, '加载这张外部图片'));
      await tester.pumpAndSettle();
      expect(find.textContaining('图片未加载'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    },
  );

  testWidgets('protected HTML cannot opt into the old WebView renderer', (
    tester,
  ) async {
    final note = Note(
      noteId: 'note',
      notebookId: 'book',
      userId: 'owner',
      title: 'protected',
      tags: const [],
      usn: 1,
      isStarred: false,
      isTrash: false,
      isDeleted: false,
      createdTime: '',
      updatedTime: '',
      isMarkdown: false,
      blockExternalMedia: true,
      content: '<p>safe</p><img src="https://outside.test/image">',
    );
    await tester.pumpWidget(
      MaterialApp(home: NoteReaderPage(note: note, safeHtmlPreview: false)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SafeHtmlNoteBody), findsOneWidget);
    expect(find.byType(WebViewWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
