import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/privacy_shield.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:mocktail/mocktail.dart';

class _MockPermissionApi extends Mock implements PermissionApi {}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _MockPermissionApi phone;
  late List<bool> set;

  setUp(() {
    phone = _MockPermissionApi();
    set = [];
    when(() => phone.setPrivate(any())).thenAnswer((call) async => set.add(call.positionalArguments.single as bool));
  });

  void app(AppLifecycleState state) => binding.handleAppLifecycleStateChanged(state);

  testWidgets('is up before the caller goes on, and down soon after the folder was left', (tester) async {
    final sut = PrivacyShield(phone);
    await sut.raise();
    expect(set, [true]);

    sut.lower();
    expect(set, [true], reason: 'the page is still going');
    await tester.pump(const Duration(seconds: 1));
    expect(set, [true, false]);
  });

  testWidgets('the folder locks because the app leaves: up until the app is in front again', (tester) async {
    final sut = PrivacyShield(phone);
    await sut.raise();
    [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused].forEach(app);
    sut.lower();
    await tester.pump(const Duration(minutes: 1));
    expect(set, [true]);

    [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed].forEach(app);
    await tester.pump(const Duration(seconds: 1));
    expect(set, [true, false]);
  });

  testWidgets('opened again right away it stays up', (tester) async {
    final sut = PrivacyShield(phone);
    await sut.raise();
    sut.lower();
    await sut.raise();
    await tester.pump(const Duration(seconds: 1));
    expect(set, [true, true]);
  });
}
