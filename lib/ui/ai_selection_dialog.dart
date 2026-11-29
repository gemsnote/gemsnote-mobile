import 'package:flutter/material.dart';

import '../core/api/api_exception.dart';
import '../l10n/app_strings.dart';
import '../services/ai_channel.dart';

({int start, int end}) aiSelectionRange(String source, int start, int end) {
  bool splitsPair(int offset) =>
      offset > 0 &&
      offset < source.length &&
      source.codeUnitAt(offset - 1) >= 0xd800 &&
      source.codeUnitAt(offset - 1) <= 0xdbff &&
      source.codeUnitAt(offset) >= 0xdc00 &&
      source.codeUnitAt(offset) <= 0xdfff;
  if (start < 0 ||
      end > source.length ||
      start >= end ||
      splitsPair(start) ||
      splitsPair(end)) {
    throw const ApiException('aiInvalidTask');
  }
  final a = source.substring(0, start).runes.length;
  final b = a + source.substring(start, end).runes.length;
  if (b - a > 8000) throw const ApiException('aiInvalidTask');
  return (start: a, end: b);
}

class AiSelectionDialog extends StatefulWidget {
  const AiSelectionDialog({
    super.key,
    required this.source,
    required this.digest,
  });
  final AiJson source;
  final String digest;
  @override
  State<AiSelectionDialog> createState() => _AiSelectionDialogState();
}

class _AiSelectionDialogState extends State<AiSelectionDialog> {
  late final TextEditingController _text;
  ({int start, int end})? _range;
  bool _replace = false;
  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: '${widget.source['content']}');
    _text.addListener(_selected);
  }

  void _selected() {
    ({int start, int end})? range;
    try {
      range = aiSelectionRange(
        _text.text,
        _text.selection.start,
        _text.selection.end,
      );
    } on ApiException {
      /* Empty or split selection is not a grant. */
    }
    setState(() => _range = range);
  }

  @override
  void dispose() {
    _text.removeListener(_selected);
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr(context, 'aiSelectPassage')),
    content: SizedBox(
      width: 600,
      height: MediaQuery.sizeOf(context).height * .55,
      child: Column(
        children: [
          Text(tr(context, 'aiSelectionHelp')),
          if (widget.source['markdown'] != true)
            Text(tr(context, 'aiSelectionRichText')),
          Expanded(
            child: TextField(
              controller: _text,
              readOnly: true,
              maxLines: null,
              expands: true,
              decoration: InputDecoration(
                labelText: tr(context, 'aiSelectionSource'),
                alignLabelWithHint: true,
              ),
            ),
          ),
          if (widget.source['markdown'] == true)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr(context, 'aiSelectionReplace')),
              value: _replace,
              onChanged: (v) => setState(() => _replace = v),
            ),
          Text(
            tr(context, 'aiSelectionCount', [
              _range == null ? 0 : _range!.end - _range!.start,
            ]),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        onPressed: _range == null
            ? null
            : () => Navigator.pop(context, <String, Object?>{
                'usn': widget.source['usn'],
                'contentDigest': widget.digest,
                'start': _range!.start,
                'end': _range!.end,
                'mode': _replace ? 'replace' : 'reference',
              }),
        child: Text(tr(context, 'aiSelectionUse')),
      ),
    ],
  );
}
