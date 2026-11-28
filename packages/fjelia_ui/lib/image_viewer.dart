/// Shared fullscreen image viewer + group members for Fjelia mobile/desktop.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

/// One member row in a group chat (name + photo), shared rendering data.
class FjeliaGroupMember {
  const FjeliaGroupMember({
    required this.name,
    this.person,
    this.photo,
    this.role,
  });

  final String name;
  final String? person;
  final Uint8List? photo;
  final String? role;
}

/// Shows [image] fullscreen, pinch-zoomable/pannable. [actions] e.g. share /
/// save-to-album buttons provided by the app (platform plugins stay in apps).
/// No `Opacity` over blurred glows; solid black backdrop.
Future<void> showFjeliaImageViewer(
  BuildContext context, {
  required ImageProvider image,
  String? title,
  List<Widget> actions = const [],
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black,
    builder: (ctx) => FjeliaImageViewer(
      image: image,
      title: title,
      actions: actions,
      onClose: () => Navigator.of(ctx).pop(),
    ),
  );
}

class FjeliaImageViewer extends StatelessWidget {
  const FjeliaImageViewer({
    super.key,
    required this.image,
    this.title,
    this.actions = const [],
    required this.onClose,
  });

  final ImageProvider image;
  final String? title;
  final List<Widget> actions;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: title == null ? null : Text(title!),
        actions: [
          ...actions,
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: onClose,
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 8,
          child: Image(image: image, fit: BoxFit.contain),
        ),
      ),
    );
  }
}

/// Group chat header: **all members names + pictures**, shared. Reuses
/// [FjeliaGroupMember]; no app-local duplicate.
class FjeliaGroupMembers extends StatelessWidget {
  const FjeliaGroupMembers({super.key, required this.members, this.title});

  final List<FjeliaGroupMember> members;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null)
          Text(title!, style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final m in members)
              Chip(
                avatar: CircleAvatar(
                  backgroundImage: m.photo == null
                      ? null
                      : MemoryImage(m.photo!),
                  child: m.photo == null
                      ? Text(
                          m.name.trim().isEmpty
                              ? '?'
                              : m.name.trim().substring(0, 1).toUpperCase(),
                          style: const TextStyle(fontSize: 10),
                        )
                      : null,
                ),
                label: Text(m.name, overflow: TextOverflow.ellipsis),
                side: BorderSide(color: scheme.outlineVariant),
              ),
          ],
        ),
      ],
    );
  }
}
