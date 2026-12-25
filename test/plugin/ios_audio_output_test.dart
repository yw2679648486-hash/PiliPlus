import 'package:PiliPlus/plugin/pl_player/models/ios_audio_output.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sound alone is played in a way that lets the phone rest', () {
    String first(IOSAudioOutput output, bool isAudioOnly) =>
        output.ao(isAudioOnly: isAudioOnly).split(',').first;
    expect(first(.auto, true), 'avfoundation');
    expect(first(.auto, false), 'audiounit');
    for (final isAudioOnly in [true, false]) {
      expect(first(.audiounit, isAudioOnly), 'audiounit');
      expect(first(.avfoundation, isAudioOnly), 'avfoundation');
      // The other one has to be there in case it fails.
      for (final output in IOSAudioOutput.values) {
        expect(output.ao(isAudioOnly: isAudioOnly).split(','), hasLength(2));
      }
    }
  });
}
