import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/ai_channel.dart';

class AiTransferCard extends StatelessWidget {
  const AiTransferCard({super.key, required this.transfer});
  final AiJson transfer;

  String _readers(BuildContext context, Object? raw) {
    final items = (raw as List? ?? const []).map(AiChannel.object).toList();
    if (items.isEmpty) return tr(context, 'aiOnlyYou');
    return tr(context, 'aiReaders', [
      items
          .map(
            (u) => '${u['username'] ?? ''}'.isNotEmpty
                ? '${u['username']}'
                : '${u['userId']}',
          )
          .join(', '),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final source = AiChannel.object(transfer['source']);
    final book = transfer['sourceNotebook'] is Map
        ? AiChannel.object(transfer['sourceNotebook'])
        : <String, Object?>{};
    final target = AiChannel.object(transfer['targetNotebook']);
    final access = AiChannel.object(transfer['access']);
    final files = (transfer['attachments'] as List? ?? const [])
        .map(AiChannel.object)
        .toList();
    final size = ((transfer['totalBytes'] as num? ?? 0) / 1024 / 1024)
        .toStringAsFixed(2);
    final copying = transfer['operation'] == 'copy';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(context, copying ? 'aiCopyPending' : 'aiMovePending'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            SelectableText(
              tr(context, 'aiTransferSource', [
                '${source['title']}',
                '${book['title'] ?? tr(context, 'aiUnfiled')}',
              ]),
            ),
            SelectableText(
              tr(context, 'aiTransferTarget', ['${target['title']}']),
            ),
            Text(
              tr(context, 'aiTransferFiles', [
                source['markdown'] == true ? 'MD' : 'RT',
                files.length,
                size,
              ]),
            ),
            SelectableText(
              tr(context, 'aiReadersBefore', [
                _readers(context, access['before']),
              ]),
            ),
            SelectableText(
              tr(context, 'aiReadersAfter', [
                _readers(context, access['after']),
              ]),
            ),
            Text(tr(context, copying ? 'aiCopyHelp' : 'aiMoveHelp')),
            if (files.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(tr(context, 'aiAttachmentList')),
                children: [
                  for (final f in files) Text('${f['title']} · ${f['size']} B'),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
