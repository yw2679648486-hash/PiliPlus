import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/models/common/enum_with_label.dart';

/// Stored by index, only append.
enum SuperResolutionType with EnumWithLabel {
  disable('禁用', []),
  efficiency('动漫·均衡', Assets.mpvAnime4KShadersLite),
  quality('动漫·高画质', Assets.mpvAnime4KShaders),
  animeLight('动漫·省电', Assets.mpvAnime4KShadersFast),
  game('游戏·清晰', Assets.mpvGameShaders),
  light('通用·省电', Assets.mpvFsrShaders),
  ;

  @override
  final String label;
  final List<String> shaders;
  const SuperResolutionType(this.label, this.shaders);
}
