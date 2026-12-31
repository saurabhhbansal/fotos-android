import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/feature_message.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/phone_upkeep.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_handler.provider.dart';
import 'package:immich_mobile/providers/websocket.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:immich_mobile/utils/provider_utils.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/immich_logo.dart';
import 'package:immich_mobile/widgets/common/immich_title_text.dart';
import 'package:immich_mobile/widgets/common/people_consent.dart';
import 'package:immich_mobile/widgets/common/photos_consent.dart';
import 'package:logging/logging.dart';
import 'package:url_launcher/url_launcher.dart';

/// The way in: Drime's own page in the browser, or an access token. Then, if there are workspaces, which of them is the
/// library.
class DrimeLogin extends ConsumerStatefulWidget {
  /// Drime ended the sign-in: with the same account everything goes on as it was
  final bool isReconnect;

  const DrimeLogin({super.key, this.isReconnect = false});

  @override
  ConsumerState<DrimeLogin> createState() => _DrimeLoginState();
}

class _DrimeLoginState extends ConsumerState<DrimeLogin> {
  static final _log = Logger('DrimeLogin');

  final _token = TextEditingController();
  bool _busy = false;
  bool _byToken = false;
  String? _problem;

  /// The person signed in with another account than the one this phone has the library of
  bool _isOther = false;

  /// Set once signed in while there is a choice
  List<DrimeWorkspace>? _libraries;
  int _library = 0;

  DrimeService get _drime => DrimeService.instance;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
      _isOther = false;
    });
    // the person who was signed in before, if somebody was
    ref.invalidate(currentUserProvider);
    String? problem;
    var isOther = false;
    try {
      await action();
    } on DrimeException catch (error) {
      problem = error.message;
      isOther = error.status == DrimeOAuth.otherAccount;
    } on PlatformException catch (error) {
      // the person closed the page
      problem = error.code == 'CANCELED' ? null : 'The sign-in page could not be opened.';
    } catch (error, stack) {
      _log.severe('Sign-in failed', error, stack);
      problem = 'The sign-in did not work. Please try again.';
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _problem = problem;
        _isOther = isOther;
      });
    }
  }

  Future<void> _browser({int attempt = 0}) async {
    final start = await _drime.call('sign-in', {'attempt': attempt});
    await FlutterWebAuth2.authenticate(url: start['url'] as String, callbackUrlScheme: DrimeOAuth.doneScheme);
    final Map<String, dynamic> answer;
    try {
      answer = await _drime.call('sign-in/finish', {'isEmpty': _isEmpty});
    } on DrimeException catch (error) {
      if (error.message == 'invalid_scope' && attempt + 1 < DrimeOAuth.attempts.length) {
        return _browser(attempt: attempt + 1);
      }
      rethrow;
    }
    await _goOn(answer);
  }

  Future<void> _useToken() async {
    final answer = await _drime.call('token', {'token': _token.text, 'isEmpty': _isEmpty});
    _token.clear();
    await _goOn(answer);
  }

  /// Whether the app itself knows nothing of the library any more
  bool get _isEmpty => Store.tryGet(StoreKey.accessToken) == null;

  Future<void> _goOn(Map<String, dynamic> answer) async {
    if (answer['isSame'] != true) {
      // the switch was meant for somebody else's library
      await SettingsRepository.instance.write(SettingsKey.backupEnabled, false);
      await SettingsRepository.instance.write(SettingsKey.backupDecided, false);
      return _look();
    }
    await ref.read(reconnectProvider.notifier).refresh();
    if (!widget.isReconnect) {
      return _enter();
    }
    unawaited(_sync());
    if (mounted) {
      unawaited(context.maybePop());
    }
  }

  /// The way to another account
  Future<void> _signOutOld() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: context.t.sign_out_old_account,
        content: context.t.sign_out_old_account_description,
        ok: context.t.sign_out,
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final (router, auth, socket) = (
      context.router,
      ref.read(authProvider.notifier),
      ref.read(websocketProvider.notifier),
    );
    await _run(() async {
      await _drime.call('sign-out');
      await auth.logout();
      socket.disconnect();
      if (widget.isReconnect) {
        unawaited(router.replaceAll([const LoginRoute()]));
      }
    });
  }

  Future<void> _look() async {
    final answer = await _drime.device('libraries');
    final libraries = [
      for (final library in answer['libraries'] as List) (id: library['id'] as int, name: library['name'] as String),
    ];
    if (libraries.isEmpty) {
      return _enter();
    }
    setState(() => _libraries = libraries);
  }

  Future<void> _choose() async {
    await _drime.device('library', {'id': _library});
    await _enter();
  }

  Future<void> _enter() async {
    invalidateAllApiRepositoryProviders(ref);
    await NetworkRepository.setHeaders(const {}, [_drime.endpoint], token: _drime.secret);
    if (!await ref.read(authProvider.notifier).saveAuthInfo(accessToken: _drime.secret)) {
      throw const DrimeException(0, 'Your Drime account could not be read. Please try again.');
    }
    if (mounted) {
      await askForPhotos(Navigator.of(context, rootNavigator: true), ref.read(galleryPermissionNotifier.notifier));
    }
    unawaited(_sync(isFirst: true));
    if (!mounted) {
      return;
    }
    ref.read(websocketProvider.notifier).connect();
    unawaited(ref.read(featureMessageServiceProvider).markSeen());
    // asked once
    final needsConsent = !SettingsRepository.instance.appConfig.backup.decided;
    final navigator = context.router.root.navigatorKey.currentState;
    unawaited(context.router.replaceAll([const TabShellRoute(), if (needsConsent) const BackupConsentRoute()]));
    if (!needsConsent && navigator != null) {
      unawaited(askAboutPeopleOnce(navigator));
    }
  }

  Future<void> _sync({bool isFirst = false}) async {
    final manager = ref.read(backgroundSyncProvider);
    final viewIntent = ref.read(viewIntentHandlerProvider);
    final upkeep = ref.read(phoneUpkeepProvider);
    final syncAlbums = ref.read(syncAlbumsProvider);
    final backup = ref.read(backupProvider.notifier);
    final shared = ref.read(waitingSharesProvider.notifier);
    if (isFirst) {
      await manager.syncLocal(full: true);
    }
    final isSynced = await manager.syncRemote();
    await viewIntent.flushDeferredViewIntent();
    // with the same account again the switch is as it was. The backup reads what it sends by itself.
    final user = Store.tryGet(StoreKey.currentUser);
    if (isSynced) {
      unawaited(shared.send());
    }
    if (isSynced && user != null && SettingsRepository.instance.appConfig.backup.enabled) {
      unawaited(backup.startForegroundBackup(user.id));
    }
    await manager.hashAssets();
    await upkeep.run();
    await syncAlbums();
  }

  @override
  Widget build(BuildContext context) {
    final libraries = _libraries;
    final problem = _problem;
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight - 48),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    const Center(child: ImmichLogo(size: 112)),
                    const ImmichTitleText(),
                    ...libraries == null ? _signIn(context) : _choice(context, libraries),
                    if (problem != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          problem,
                          textAlign: TextAlign.center,
                          style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.error),
                        ),
                      ),
                    if (_isOther)
                      OutlinedButton(
                        onPressed: _busy ? null : () => unawaited(_signOutOld()),
                        child: Text(context.t.sign_out_old_account),
                      ),
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Center(child: SizedBox.square(dimension: 28, child: CircularProgressIndicator())),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _signIn(BuildContext context) => [
    Text(
      widget.isReconnect ? context.t.reconnect_drime_description : 'Your photos, backed up to your own Drime.',
      textAlign: TextAlign.center,
      style: context.textTheme.bodyLarge?.copyWith(color: context.colorScheme.onSurfaceVariant),
    ),
    const SizedBox(height: 24),
    if (_byToken) ...[
      TextField(
        controller: _token,
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
          labelText: 'Access token',
          helperText: 'Create one in Drime: Settings → Developers',
          helperMaxLines: 2,
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => unawaited(_run(_useToken)),
      ),
      FilledButton(onPressed: _busy ? null : () => unawaited(_run(_useToken)), child: const Text('Connect')),
    ] else
      FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: _busy ? null : () => unawaited(_run(_browser)),
        child: const Text('Sign in with Drime'),
      ),
    TextButton(
      onPressed: _busy
          ? null
          : () => setState(() {
              _byToken = !_byToken;
              _problem = null;
            }),
      child: Text(_byToken ? 'Sign in with Drime instead' : 'Use an access token'),
    ),
    if (!widget.isReconnect) ...[
      if (ref.watch(waitingSharesProvider) case final waiting when waiting > 0)
        Text(
          context.t.shared_files_for_sign_in(count: waiting),
          textAlign: TextAlign.center,
          style: context.textTheme.bodyMedium,
        ),
      Text(
        context.t.login_terms,
        textAlign: TextAlign.center,
        style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
      Wrap(
        alignment: WrapAlignment.center,
        children: [
          for (final (label, url) in [(context.t.about_terms, fotosTerms), (context.t.about_privacy, fotosPrivacy)])
            TextButton(
              onPressed: () => unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)),
              child: Text(label),
            ),
        ],
      ),
    ],
  ];

  List<Widget> _choice(BuildContext context, List<DrimeWorkspace> libraries) => [
    Text(context.t.library_choose_title, textAlign: TextAlign.center, style: context.textTheme.titleLarge),
    RadioGroup<int>(
      groupValue: _library,
      onChanged: (id) => setState(() => _library = id ?? 0),
      child: Column(
        children: [
          for (final (:id, :name) in [(id: 0, name: context.t.library_choose_personal), ...libraries])
            RadioListTile(value: id, enabled: !_busy, title: Text(name)),
        ],
      ),
    ),
    Text(
      _library == 0 ? context.t.library_choose_description : context.t.library_choose_shared_description,
      textAlign: TextAlign.center,
      style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
    ),
    FilledButton(
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      onPressed: _busy ? null : () => unawaited(_run(_choose)),
      child: Text(context.t.continue$),
    ),
  ];
}
