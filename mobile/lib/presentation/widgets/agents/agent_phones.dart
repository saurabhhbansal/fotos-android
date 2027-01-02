import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/agents/agent_phones.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/agents/agent_blocks.dart';
import 'package:share_plus/share_plus.dart';

/// "Your phones": whose library the assistants see, once more than one phone uses the server
class AgentPhonesSection extends StatelessWidget {
  /// [AgentTurn] by its name
  final String turn;
  final bool isShared;

  /// Of the phone that writes; null: none does, or it is not known
  final String? writerName;
  final VoidCallback? onTakeOver;
  final VoidCallback? onAddPhone;

  const AgentPhonesSection({
    required this.turn,
    required this.isShared,
    required this.writerName,
    required this.onTakeOver,
    required this.onAddPhone,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final isWriting = turn == AgentTurn.mine.name || turn == AgentTurn.claim.name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AgentTitle(t.agents_phones),
        if (isWriting && isShared) ListTile(title: Text(t.agents_library), subtitle: Text(t.agents_library_this)),
        if (turn == AgentTurn.another.name) ...[
          ListTile(title: Text(t.agents_library), subtitle: Text(writerName ?? t.agents_library_none)),
          AgentButton(t.agents_use_this_library, onTakeOver),
        ],
        if (turn == AgentTurn.outdated.name)
          AgentAbout(t.agents_phones_outdated)
        else ...[
          ListTile(title: Text(t.agents_add_phone), trailing: const Icon(Icons.chevron_right), onTap: onAddPhone),
          AgentAbout(
            !isWriting
                ? t.agents_phones_another
                : isShared
                ? t.agents_phones_mine_shared
                : t.agents_phones_alone,
          ),
        ],
      ],
    );
  }
}

/// The code with which another phone takes the server of this one
class AgentCodeDialog extends StatelessWidget {
  final String code;

  const AgentCodeDialog(this.code, {super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return AlertDialog(
      scrollable: true,
      title: Text(t.agents_add_phone),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AgentCopyTile(title: t.agents_code, value: code, isSecret: true),
          ListTile(
            title: Text(t.agents_code_send),
            trailing: const Icon(Icons.share_rounded),
            onTap: () => unawaited(Share.share(code)),
          ),
          AgentAbout(t.agents_code_about),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t.close))],
    );
  }
}
