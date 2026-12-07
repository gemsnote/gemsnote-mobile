import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/external_note_image.dart';

/// Bytes and permission belong only to this rendered image. Rebuilding the
/// preview after a body/account change starts with a blocked placeholder again.
class ExternalNoteImage extends StatefulWidget {
  const ExternalNoteImage({
    super.key,
    required this.access,
    required this.uri,
    this.alt,
  });
  final ExternalImageAccess access;
  final Uri uri;
  final String? alt;
  @override
  State<ExternalNoteImage> createState() => _ExternalNoteImageState();
}

class _ExternalNoteImageState extends State<ExternalNoteImage> {
  ExternalNoteImageDownload? _download;
  Uint8List? _bytes;
  bool _busy = false;
  bool _failed = false;
  int _generation = 0;
  @override
  void didUpdateWidget(ExternalNoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri ||
        oldWidget.access.identity != widget.access.identity) {
      _generation++;
      _download?.close();
      _bytes = null;
      _busy = _failed = false;
    }
  }

  @override
  void dispose() {
    _download?.close();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    final generation = _generation;
    final access = widget.access;
    final target = access.target(widget.uri);
    if (target == null) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await access.validate();
      if (!mounted || generation != _generation) return;
      final allow = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr(context, 'externalImageTitle')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr(context, 'externalImageWarning', [target.origin])),
                const SizedBox(height: 12),
                SelectableText(target.toString()),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr(context, 'm0026')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr(context, 'externalImageLoad')),
            ),
          ],
        ),
      );
      if (allow != true || !mounted || generation != _generation) return;
      final download = _download = ExternalNoteImageDownload();
      final bytes = await download.load(access, target);
      if (mounted && generation == _generation) setState(() => _bytes = bytes);
    } on Object {
      if (mounted && generation == _generation) setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes != null) {
      return Image(
        image: ResizeImage(
          MemoryImage(_bytes!),
          width: 2048,
          height: 2048,
          policy: ResizeImagePolicy.fit,
        ),
        semanticLabel: widget.alt,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Text(tr(context, 'externalImageFailed')),
      );
    }
    return Container(
      padding: const EdgeInsets.all(12),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(context, 'externalImageBlocked')),
          if (widget.alt?.isNotEmpty == true) Text(widget.alt!),
          if (_failed)
            Text(
              tr(context, 'externalImageFailed'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          TextButton.icon(
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.image_outlined),
            label: Text(
              tr(context, _busy ? 'externalImageLoading' : 'externalImageLoad'),
            ),
          ),
        ],
      ),
    );
  }
}
