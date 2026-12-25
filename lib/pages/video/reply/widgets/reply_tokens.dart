import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart'
    show Content;

typedef ReplyToken = ({String text, bool isSpecial});

/// The parts of a comment: text, and what needs to be shown in another way.
abstract final class ReplyTokens {
  static final _cache = Expando<({String message, List<ReplyToken> tokens})>();

  static final _common = [
    r'(?:\d+[:：])?\d+[:：]\d+',
    r'\{vote:\d+?\}',
    Constants.urlRegex.pattern,
  ].join('|');
  static final _commonRegExp = RegExp(_common);

  /// Comments are built again whenever they scroll into view.
  static List<ReplyToken> of(Content content) {
    final message = content.message;
    if (_cache[content] case final cached? when cached.message == message) {
      return cached.tokens;
    }
    final tokens = _split(content);
    _cache[content] = (message: message, tokens: tokens);
    return tokens;
  }

  static RegExp _patternFor(Content content) {
    final names = [
      ...content.emotes.keys,
      ...content.topics.keys.map((e) => '#$e#'),
      ...content.atNameToMid.keys.map((e) => '@$e'),
      ...content.urls.keys,
    ];
    if (names.isEmpty) return _commonRegExp;
    return RegExp([...names.map(RegExp.escape), _common].join('|'));
  }

  static List<ReplyToken> _split(Content content) {
    final message = content.message;
    final tokens = <ReplyToken>[];
    var end = 0;
    for (final match in _patternFor(content).allMatches(message)) {
      if (match.start > end) {
        tokens.add((
          text: message.substring(end, match.start),
          isSpecial: false,
        ));
      }
      if (match.end > match.start) {
        tokens.add((text: match[0]!, isSpecial: true));
      }
      end = match.end;
    }
    if (end < message.length) {
      tokens.add((text: message.substring(end), isSpecial: false));
    }
    return tokens;
  }
}
