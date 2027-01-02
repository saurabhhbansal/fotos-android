import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/report_sender.dart';
import 'package:immich_mobile/utils/report_rules.dart';

void main() {
  final report = ReportRequest(
    kind: ReportKind.problem,
    app: '1.0 (3)',
    title: 'Ünicode 👍',
    note: 'Ünicode 👍',
    reply: '',
    report: '== Log',
  );

  late HttpServer server;
  late int answer;
  Map<String, dynamic>? received;
  HttpHeaders? headers;

  setUp(() async {
    answer = HttpStatus.ok;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      headers = request.headers;
      received = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
      request.response.statusCode = answer;
      await request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  Uri address() => Uri.parse('http://127.0.0.1:${server.port}/report');

  test('posts the report as JSON, with nothing of the Drime account', () async {
    await sendReport(report, to: address());

    expect(received, report.toJson());
    expect(headers?.contentType?.mimeType, 'application/json');
    expect(headers?.value('authorization'), isNull);
  });

  test('says why a report did not go', () async {
    answer = HttpStatus.tooManyRequests;
    await expectLater(sendReport(report, to: address()), throwsA(ReportFailure.busy));
    answer = HttpStatus.serviceUnavailable;
    await expectLater(sendReport(report, to: address()), throwsA(ReportFailure.unavailable));
    final gone = address();
    await server.close(force: true);
    await expectLater(sendReport(report, to: gone), throwsA(ReportFailure.offline));
  });
}
