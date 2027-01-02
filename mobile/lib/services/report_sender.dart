import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/utils/report_rules.dart';

/// Where problem reports go: the website, which mails them to the developer
final reportAddress = Uri.parse('https://fotos.saurabhbansal.dev/report');

enum ReportFailure implements Exception {
  /// No answer: no connection, or a broken one
  offline,

  /// Too many reports in a short time
  busy,

  /// The website can't pass it on at the moment
  unavailable,
}

/// Sends a report; only when the person taps Send. With a client of its own, which knows nothing of the Drime account.
/// Throws a [ReportFailure].
Future<void> sendReport(ReportRequest report, {Uri? to}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final request = await client.postUrl(to ?? reportAddress);
    final body = utf8.encode(jsonEncode(report.toJson()));
    request.headers.contentType = ContentType.json;
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close().timeout(const Duration(seconds: 60));
    await response.drain<void>();
    switch (response.statusCode) {
      case HttpStatus.ok:
        return;
      case HttpStatus.tooManyRequests:
        throw ReportFailure.busy;
      default:
        throw ReportFailure.unavailable;
    }
  } on ReportFailure {
    rethrow;
  } catch (_) {
    throw ReportFailure.offline;
  } finally {
    client.close(force: true);
  }
}
