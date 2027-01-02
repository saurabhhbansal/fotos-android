import 'dart:convert';

import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';

/// Several phones, one server (section 8b of `docs/mcp-format.md` of the iPhone app, there `AgentPhones.swift`).

/// The code a connected phone shows and another one takes: the keys of the server and the folder it reads. It is a
/// password: never written to Drime or to a log.
class AgentJoinCode {
  static const prefix = 'fotos-join-1:';
  static const _maxLength = 4096;

  /// The MCP address, "https://…/mcp"
  final String url;
  final String access;
  final String manage;
  final int folder;

  /// The Cloudflare account, if the app made the server: with it the other phone can update or remove it too
  final String? account;

  const AgentJoinCode({
    required this.url,
    required this.access,
    required this.manage,
    required this.folder,
    this.account,
  });

  AgentKeys get keys => (access: access, manage: manage, url: url);

  String get text {
    final json = jsonEncode({'url': url, 'access': access, 'manage': manage, 'folder': folder, 'account': ?account});
    return prefix + base64Url.encode(utf8.encode(json)).replaceAll('=', '');
  }

  /// The server's address without "/mcp": what the app calls
  Uri get base => _base(url)!;

  static Uri? _base(String url) {
    final uri = Uri.tryParse(url);
    final isRight =
        uri != null &&
        uri.scheme == 'https' &&
        uri.host.contains('.') &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.path == '/mcp';
    return isRight ? Uri(scheme: 'https', host: uri.host, port: uri.hasPort ? uri.port : null) : null;
  }

  /// A key goes into a header: nothing that could not be a key of the server
  static bool _isKey(Object? text, String prefix) =>
      text is String && RegExp('^$prefix[A-Za-z0-9_-]{16,124}\$').hasMatch(text);

  /// null: not a code, or not a whole one. Messengers wrap long lines, so white space does not count.
  static AgentJoinCode? read(String text) {
    final compact = text.replaceAll(RegExp(r'\s'), '');
    if (!compact.startsWith(prefix) || compact.length > _maxLength) {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(compact.substring(prefix.length)))));
    } on FormatException {
      return null;
    }
    if (json case {
      'url': final String url,
      'access': final String access,
      'manage': final String manage,
      'folder': final int folder,
    }) {
      final account = json['account'];
      if (_base(url) != null &&
          _isKey(access, 'hrk_') &&
          _isKey(manage, 'hrm_') &&
          folder > 0 &&
          (account == null || account is String && Cloudflare.isAccount(account))) {
        return AgentJoinCode(url: url, access: access, manage: manage, folder: folder, account: account as String?);
      }
    }
    return null;
  }
}

/// What "agent-writer-v1.json" in the agent folder says
sealed class AgentWriterFile {
  static const _format = 'homeroll-agent-writer';

  const AgentWriterFile();

  static AgentWriterFile read(List<int> bytes) {
    if (bytes.length > AgentWriter.maxBytes) {
      return const UnreadableWriterFile();
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      json = null;
    }
    if (json case {'format': _format, 'version': final int version}) {
      if (version > AgentFormat.version) {
        return const NewerWriterFile();
      }
      return AgentWriter.fromJson(json as Map<String, dynamic>) ?? const UnreadableWriterFile();
    }
    return const UnreadableWriterFile();
  }
}

/// No file: a connection from before there was one
class NoWriterFile extends AgentWriterFile {
  const NoWriterFile();
}

/// Written by a newer version of the app
class NewerWriterFile extends AgentWriterFile {
  const NewerWriterFile();
}

class UnreadableWriterFile extends AgentWriterFile {
  const UnreadableWriterFile();
}

/// The one phone that writes the list and applies changes
class AgentWriter extends AgentWriterFile {
  static const prefix = 'agent-writer-v1';
  static const fileName = '$prefix.json';
  static const maxBytes = 10000;

  /// The phone's ID of `docs/devices-format.md`; null: no phone writes
  final String? writer;
  final String? name;
  final String? platform;

  /// Unix seconds: when the writer took over; null: it always was this one
  final int? since;

  /// A second phone has joined
  final bool isShared;

  const AgentWriter({this.writer, this.name, this.platform, this.since, this.isShared = false});

  static AgentWriter? fromJson(Map<String, dynamic> json) {
    final (writer, name, platform, since, shared) = (
      json['writer'],
      json['name'],
      json['platform'],
      json['since'],
      json['shared'],
    );
    final isRight = writer is String? && name is String? && platform is String? && since is int? && shared is bool?;
    if (!isRight) {
      return null;
    }
    return AgentWriter(
      writer: writer,
      name: name == null ? null : AgentText.line(name, 60),
      platform: platform,
      since: since,
      isShared: shared == true,
    );
  }

  Map<String, Object?> toJson() => {
    'format': AgentWriterFile._format,
    'version': AgentFormat.version,
    'writer': ?writer,
    'name': ?name,
    'platform': ?platform,
    'since': ?since,
    if (isShared) 'shared': true,
  };

  AgentWriter shared() => AgentWriter(writer: writer, name: name, platform: platform, since: since, isShared: true);

  /// A change made looking at the list of the phone that wrote before: it names that phone's library.
  /// [base]: the generation of the list the assistant saw; 0: it saw none
  bool outdates(int base) => since != null && base > 0 && base < since!;
}

/// What [AgentWriterFile] means for one phone
enum AgentTurn {
  mine,

  /// Nobody is named yet: this phone may name itself once the server has taken its key
  claim,

  /// Another phone writes, or none does
  another,

  /// A newer version of the app wrote the file
  outdated;

  static AgentTurn of(AgentWriterFile file, String device) => switch (file) {
    NoWriterFile() => claim,
    NewerWriterFile() => outdated,
    UnreadableWriterFile() => another,
    AgentWriter(:final writer) => writer == device ? mine : another,
  };
}
