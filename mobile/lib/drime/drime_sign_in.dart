import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_service.dart';

/// "Sign in with Drime": its page in the browser, then the app's server takes it from there. Where Drime does not grant
/// all that is asked for, it is asked again for less. [isEmpty]: the app has nothing of the library, so it gets all of
/// it. Returns what the server says of the sign-in; a `PlatformException` means the person closed the page.
Future<Map<String, dynamic>> signInWithDrime(DrimeService drime, {required bool isEmpty, int attempt = 0}) async {
  final start = await drime.call('sign-in', {'attempt': attempt});
  await FlutterWebAuth2.authenticate(url: start['url'] as String, callbackUrlScheme: DrimeOAuth.doneScheme);
  try {
    return await drime.call('sign-in/finish', {'isEmpty': isEmpty});
  } on DrimeException catch (error) {
    if (error.message == 'invalid_scope' && attempt + 1 < DrimeOAuth.attempts.length) {
      return signInWithDrime(drime, isEmpty: isEmpty, attempt: attempt + 1);
    }
    rethrow;
  }
}
