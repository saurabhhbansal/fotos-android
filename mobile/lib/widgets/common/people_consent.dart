import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/consent_page.dart';
import 'package:logging/logging.dart';

/// Shown once by itself, to somebody who has not answered yet: new ones, and those who had people before there was a
/// question. A phone that can't look for faces does not ask.
Future<void> askAboutPeopleOnce(NavigatorState navigator) async {
  try {
    final state = await DrimeService.instance.peopleCopy();
    if (state.canFind && state.isAllowed == null && navigator.mounted) {
      await navigator.push(MaterialPageRoute<bool>(builder: (_) => PeopleConsentPage(state: state)));
    }
  } on Exception catch (error, stack) {
    // the next start asks
    Logger('PeopleConsent').warning('Could not ask about people', error, stack);
  }
}

/// May the app look for faces and put them into groups, and may a copy of that go to the person's own Drime? Nobody's face
/// is looked for before a yes; everything else in the search works without it (`FaceConsentPage` of the iPhone app).
/// Gives back true once it was allowed.
class PeopleConsentPage extends StatefulWidget {
  final PeopleState state;

  const PeopleConsentPage({super.key, required this.state});

  @override
  State<PeopleConsentPage> createState() => _PeopleConsentPageState();
}

class _PeopleConsentPageState extends State<PeopleConsentPage> {
  /// Off for somebody new. Who has the copy already sees it as it was.
  late bool _isKept = widget.state.isKept;
  bool _isBusy = false;
  bool _hasFailed = false;

  Future<void> _answer(bool isYes) async {
    setState(() {
      _isBusy = true;
      _hasFailed = false;
    });
    try {
      await DrimeService.instance.peopleCopy(isYes ? 'allow' : 'refuse', isYes && _isKept);
      if (mounted) {
        Navigator.of(context).pop(isYes);
      }
    } on Exception catch (error, stack) {
      Logger('PeopleConsent').severe('Could not keep the answer', error, stack);
      if (mounted) {
        setState(() {
          _isBusy = false;
          _hasFailed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final quiet = context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant);
    return ConsentPage(
      icon: Icons.people_alt_outlined,
      title: t.people_ask_title,
      points: [
        (Icons.face_outlined, t.people_ask_what),
        (Icons.smartphone_outlined, t.people_ask_where),
        (Icons.tag, t.people_ask_numbers),
        (Icons.search, t.people_ask_without),
        if (widget.state.isAllowed == null && widget.state.isAnyoneKnown) (Icons.history, t.people_ask_known),
      ],
      yes: t.people_ask_yes,
      no: t.not_now,
      onAnswer: _isBusy ? null : (isYes) => unawaited(_answer(isYes)),
      extra: [
        if (widget.state.isPossible)
          Card.filled(
            color: context.colorScheme.surfaceContainer,
            margin: EdgeInsets.zero,
            child: SwitchListTile.adaptive(
              value: _isKept,
              onChanged: _isBusy ? null : (isOn) => setState(() => _isKept = isOn),
              title: Text(t.people_in_drime),
              subtitle: Text(t.people_in_drime_about),
              isThreeLine: true,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(t.people_ask_later, style: quiet),
        ),
        if (_hasFailed)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              t.scaffold_body_error_occurred,
              style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.error),
            ),
          ),
      ],
    );
  }
}

/// In place of people that nobody has allowed to look for (`PeopleOffer`)
class PeopleOffer extends StatefulWidget {
  const PeopleOffer({super.key});

  @override
  State<PeopleOffer> createState() => _PeopleOfferState();
}

class _PeopleOfferState extends State<PeopleOffer> {
  PeopleState? _state;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    try {
      final state = await DrimeService.instance.peopleCopy();
      if (mounted) {
        setState(() => _state = state);
      }
    } on Exception catch (error, stack) {
      Logger('PeopleConsent').warning('Could not read whether people are wanted', error, stack);
    }
  }

  Future<void> _ask(PeopleState state) async {
    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => PeopleConsentPage(state: state)));
    if (mounted) {
      await _read();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final state = _state;
    if (state == null) {
      return const SizedBox.shrink();
    }
    final isOffered = state.canFind && state.isAllowed != true;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            Icon(Icons.people_alt_outlined, size: 56, color: context.colorScheme.onSurfaceVariant),
            Text(
              isOffered ? t.people_offer : t.people_none_yet,
              textAlign: TextAlign.center,
              style: context.textTheme.titleMedium,
            ),
            if (isOffered)
              FilledButton.tonal(onPressed: () => unawaited(_ask(state)), child: Text(t.people_offer_button)),
          ],
        ),
      ),
    );
  }
}
