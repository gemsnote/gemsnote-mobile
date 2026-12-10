import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';

Future<Map<String, Object?>?> confirmSharedCopy(
  BuildContext context,
  AuthRepository repository,
  StoredSession session,
  String ownerId,
  String sourceId,
  String kind,
) async {
  final targets = await repository.sharedCopyTargets(
    session,
    ownerId,
    sourceId,
    kind,
  );
  if (!context.mounted) return null;
  if (targets.isEmpty) return {};
  var selected = targets.first['id'] as String;
  return showDialog<Map<String, Object?>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(tr(context, 'sharedCopyExists')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr(context, 'sharedCopyUpdateWarning')),
              DropdownButtonFormField<String>(
                initialValue: selected,
                isExpanded: true,
                items: [
                  for (final target in targets)
                    DropdownMenuItem(
                      value: target['id'] as String,
                      child: Text(
                        target['title'] as String,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (id) {
                  if (id != null) setState(() => selected = id);
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(context, 'm0026')),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(context, <String, Object?>{'copyMode': 'new'}),
            child: Text(tr(context, 'sharedCopyNew')),
          ),
          FilledButton(
            onPressed: () {
              final target = targets.firstWhere((t) => t['id'] == selected);
              Navigator.pop(context, <String, Object?>{
                'copyMode': 'update',
                'targetId': selected,
                'usn': target['usn'],
              });
            },
            child: Text(tr(context, 'sharedCopyUpdate')),
          ),
        ],
      ),
    ),
  );
}
