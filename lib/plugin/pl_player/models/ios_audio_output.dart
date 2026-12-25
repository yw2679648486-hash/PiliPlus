import 'package:PiliPlus/models/common/enum_with_label.dart';

/// The audio outputs of mpv on iOS.
enum IOSAudioOutput implements EnumWithLabel {
  auto('自动'),
  audiounit('AudioUnit'),
  avfoundation('AVFoundation'),
  ;

  @override
  final String label;
  const IOSAudioOutput(this.label);

  /// AVFoundation takes seconds of sound at once. The CPU can rest meanwhile,
  /// but a new speed is heard as much later, which is only fine without a
  /// video. The other one is there in case the first doesn't work.
  String ao({required bool isAudioOnly}) => switch (this) {
    auto => isAudioOnly ? 'avfoundation,audiounit' : 'audiounit,avfoundation',
    audiounit => 'audiounit,avfoundation',
    avfoundation => 'avfoundation,audiounit',
  };
}
