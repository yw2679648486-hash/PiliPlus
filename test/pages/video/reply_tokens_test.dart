import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart';
import 'package:PiliPlus/pages/video/reply/widgets/reply_tokens.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<String> special(Content content) => [
    for (final token in ReplyTokens.of(content))
      if (token.isSpecial) token.text,
  ];
  String all(Content content) =>
      ReplyTokens.of(content).map((e) => e.text).join();

  test('plain text is one part', () {
    final content = Content(message: '好看 (笑) [doge]');
    expect(ReplyTokens.of(content), [
      (text: '好看 (笑) [doge]', isSpecial: false),
    ]);
    expect(ReplyTokens.of(Content()), isEmpty);
  });

  test('emotes, names, topics, times, votes and links are found', () {
    final content = Content(
      message:
          '[doge][doge]@a.b 看1:23和01：02:03 #x# {vote:12} '
          'https://b23.tv/abc BV1xx411c7mD',
      emotes: [MapEntry('[doge]', Emote())],
      atNameToMid: [MapEntry('a.b', Int64(1))],
      topics: [MapEntry('x', Topic())],
      urls: [MapEntry('BV1xx411c7mD', Url())],
    );
    expect(special(content), [
      '[doge]',
      '[doge]',
      '@a.b',
      '1:23',
      '01：02:03',
      '#x#',
      '{vote:12}',
      'https://b23.tv/abc',
      'BV1xx411c7mD',
    ]);
    expect(all(content), content.message);
  });

  test('is only done once, unless the text changes', () {
    final content = Content(message: '1:23');
    final tokens = ReplyTokens.of(content);
    expect(ReplyTokens.of(content), same(tokens));
    content.message = 'a';
    expect(all(content), 'a');
  });
}
