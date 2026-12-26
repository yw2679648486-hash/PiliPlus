import 'dart:io' show Directory, Platform;

import 'package:PiliPlus/utils/storage_pref.dart';

/// What every player needs, whatever it is for.
Map<String, String> playerOptions({bool isAudioOnly = false}) => Platform.isIOS
    ? {
        'ao': Pref.iosAudioOutput.ao(isAudioOnly: isAudioOnly),
        // mpv 0.42 verifies certificates by default, but this build has none
        // to compare with, so that nothing would play. Same as mpv 0.39.
        'tls-verify': 'no',
        'log-file':
            '${Directory.systemTemp.path}/mpv${DateTime.now().millisecondsSinceEpoch}.log',
        // Otherwise mpv 0.42 mixes with the sound of other apps, and iOS shows
        // no Now Playing card and Dynamic Island for those that do.
        'audio-exclusive': 'yes',
      }
    : const {};
