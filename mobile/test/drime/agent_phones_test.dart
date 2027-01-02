import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/agents/agent_phones.dart';

void main() {
  // the cases of `scripts/check-mcp.swift` of the iPhone app
  group('the code for another phone', () {
    final access = 'hrk_${'a' * 16}_${'-' * 43}';
    final manage = 'hrm_${'_' * 43}';
    final code = AgentJoinCode(
      url: 'https://fotos-agents.someone.workers.dev/mcp',
      access: access,
      manage: manage,
      folder: 42,
      account: '0f' * 16,
    );
    String packed(String json) => AgentJoinCode.prefix + base64Url.encode(utf8.encode(json)).replaceAll('=', '');
    final fields = '"access":"$access","manage":"$manage","folder":42';

    test('is one word and is read back', () {
      final text = code.text;
      expect(text, startsWith(AgentJoinCode.prefix));
      expect(text.substring(AgentJoinCode.prefix.length), isNot(matches(RegExp(r'[+/=\s]'))));
      final read = AgentJoinCode.read(text)!;
      expect(read.text, text);
      expect(
        (read.url, read.access, read.manage, read.folder, read.account),
        (code.url, access, manage, 42, '0f' * 16),
      );
      expect(read.base, Uri.parse('https://fotos-agents.someone.workers.dev'));
    });

    test('is read when a messenger has wrapped it, without an account and with what a newer version adds', () {
      final text = code.text;
      expect(AgentJoinCode.read('  ${text.substring(0, 30)}\n ${text.substring(30)}\n')?.text, text);
      final newer = AgentJoinCode.read(packed('{"url":"https://x.example/mcp","later":1,$fields}'));
      expect(newer, isNotNull);
      expect(newer!.account, isNull);
    });

    test('is refused for any other address', () {
      for (final url in [
        'http://x.example/mcp',
        'https://x.example',
        'https://x.example/other',
        'https://u:p@x.example/mcp',
        'https://local/mcp',
        'https://x.example/mcp?a=1',
      ]) {
        expect(AgentJoinCode.read(packed('{"url":"$url",$fields}')), isNull, reason: url);
      }
    });

    test('is not read when it is cut, or holds what is no key', () {
      final text = code.text;
      for (final bad in [
        text.replaceFirst(AgentJoinCode.prefix, ''),
        text.substring(0, text.length - 20),
        AgentJoinCode.prefix,
        'hello',
        packed('{"url":"https://x.example/mcp","access":"hrk_a\\r\\nHost: y","manage":"$manage","folder":42}'),
        packed('{"url":"https://x.example/mcp","access":"$access","manage":"$manage","folder":0}'),
        packed('{"url":"https://x.example/mcp",$fields,"account":"nobody"}'),
      ]) {
        expect(AgentJoinCode.read(bad), isNull, reason: bad);
      }
    });
  });

  group('the file that names the writing phone', () {
    AgentWriterFile read(String json) => AgentWriterFile.read(utf8.encode(json));
    const mine = AgentWriter(writer: 'me', name: 'Pixel', platform: 'android', since: 100, isShared: true);

    test('is read back', () {
      final back = read(jsonEncode(mine.toJson())) as AgentWriter;
      expect(back.toJson(), mine.toJson());
      final nobody = read('{"format":"homeroll-agent-writer","version":1,"shared":true}') as AgentWriter;
      expect((nobody.writer, nobody.isShared), (null, true));
    });

    test('is not guessed at when it is newer or unreadable', () {
      expect(read('{"format":"homeroll-agent-writer","version":2,"writer":7}'), isA<NewerWriterFile>());
      for (final bad in ['{}', 'nonsense', '{"format":"homeroll-agent-writer","version":1,"writer":7}']) {
        expect(read(bad), isA<UnreadableWriterFile>(), reason: bad);
      }
    });

    test('says whose turn it is', () {
      expect(AgentTurn.of(const NoWriterFile(), 'me'), AgentTurn.claim);
      expect(AgentTurn.of(mine, 'me'), AgentTurn.mine);
      expect(AgentTurn.of(mine, 'other'), AgentTurn.another);
      expect(AgentTurn.of(const AgentWriter(isShared: true), 'me'), AgentTurn.another);
      expect(AgentTurn.of(const UnreadableWriterFile(), 'me'), AgentTurn.another);
      expect(AgentTurn.of(const NewerWriterFile(), 'me'), AgentTurn.outdated);
    });

    test('outdates what was asked looking at the list of the phone before', () {
      expect(mine.outdates(99), isTrue);
      expect(mine.outdates(100), isFalse);
      expect(mine.outdates(0), isFalse);
      expect(const AgentWriter(writer: 'me').outdates(99), isFalse);
    });
  });
}
